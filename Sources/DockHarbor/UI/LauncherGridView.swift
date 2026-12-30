import AppKit
import QuartzCore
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
        var exactBefore: Bool = false
        var gridTarget: LauncherGridPoint? = nil
        var gridColumns: Int? = nil
        var solvedPlacements: [LauncherGridPlacement]? = nil
    }

    struct FolderPopupLayout: Equatable, Sendable {
        var columns: Int
        var rows: Int
        var cellPitch: CGFloat
        var headerHeight: CGFloat
        var contentHeight: CGFloat
        var viewportHeight: CGFloat
        var frame: NSRect
        var needsScroll: Bool
        var anchorNormalized: CGPoint
    }

    var onOpen: ((LauncherApplication) -> Void)?
    var onOpenFolder: ((LauncherFolder) -> Void)?
    var onCloseFolder: (() -> Void)?
    var onRenameFolder: ((LauncherFolder) -> Void)?
    var onMenu: ((UUID, NSView, NSEvent) -> Void)?
    var onDrop: ((UUID, Drop) -> Void)?
    var onDragging: ((Bool) -> Void)?
    var allowsReordering = true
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
    private weak var hiddenDraggedTile: NSView?
    private var hiddenDraggedTileAlpha: CGFloat = 1
    private var dragStartPlacements: [LauncherGridPlacement] = []
    private var previewPlacements: [LauncherGridPlacement]?
    private var pendingReflowTarget: LauncherGridPoint?
    private var reflowWork: DispatchWorkItem?
    private weak var landingGhost: NSImageView?
    private var dragGrabOffset: NSPoint?
    private var dragStartHeight: CGFloat?
    private var dragStartBackgroundHeight: CGFloat?
    private var animateNextLayout = false
    private var lastLayoutColumns = 0
    private var dragSessionID: UInt64 = 0
    private var rootGridMetrics: (columns: Int, cell: CGFloat, left: CGFloat) = (1, 94, 12)
    private var rootBackground: LauncherGridBackground?
    private var folderForeground: LauncherGridContainer?
    private weak var folderScrollView: LauncherFolderScrollView?
    private weak var folderDocumentView: LauncherFlippedView?
    private var folderItemViews: [UUID: NSView] = [:]
    private var lastAnimatedFolderID: UUID?
    private var savedFolderScrollOriginY: CGFloat = 0
    private var rootTileViews: [UUID: NSView] = [:]
    private var rootTileSignatures: [UUID: RootTileSignature] = [:]
    private var cachedRootLayout: (
        items: [LauncherItem],
        positions: [UUID: LauncherGridPoint],
        savedColumns: Int?,
        columns: Int,
        placements: [LauncherGridPlacement]
    )?
    private var rootPositions: [UUID: LauncherGridPoint] = [:]
    private var savedGridColumns: Int?
    private var cachedCatalog: [CatalogEntry] = []
    private var lastIconRevision: UInt64?
    private var cachedFolderOverlay: (
        id: UUID,
        folder: LauncherFolder,
        width: CGFloat,
        minimumHeight: CGFloat,
        visibleOriginY: CGFloat,
        sourceFrame: NSRect?
    )?
    private var outsideWork: DispatchWorkItem?
    private var mergeWork: DispatchWorkItem?
    private var outsideArmed = false
    private var mergeArmed = false
    private let pitch: CGFloat = 94
    private let spacing: CGFloat = 6
    private static let dimmedRootAlpha: CGFloat = 0.45
    nonisolated private static let popupHeaderHeight: CGFloat = 38
    private static let popupOpenDuration: TimeInterval = 0.18
    private static let mergeDwellDelay: TimeInterval = 0.30
    private static let reflowDebounceDelay: TimeInterval = 0.12
    private static let reflowAnimationDuration: TimeInterval = 0.22
    private static let landingAnimationDuration: TimeInterval = 0.16
    override var isFlipped: Bool { true }
    var isDragging: Bool { draggedID != nil }
    var currentColumns: Int { rootGridMetrics.columns }
    var currentFolderPopupFrame: NSRect { folderArea }
    var hasScrollableFolderPopup: Bool { folderScrollView?.hasVerticalScroller == true }
    private(set) var lastLandingUsedReflowAnimation = false
    var isMergeArmedForTesting: Bool { mergeArmed }
    var isOutsideArmedForTesting: Bool { outsideArmed }

    /// Computes Samsung One UI–style in-place pop-up folder geometry:
    /// - Elastic columns by app count: 0–3 → 3, 4–12 → 4, 13–24 → 5, 25+ → 6 (clamped to panel width).
    /// - Compact height with no artificial 160pt floor, capped at 76% of the visible viewport height
    ///   (falling back to an internal vertical scroll view for large folders).
    /// - Centered over `sourceFrame` and clamped cleanly inside the visible viewport margins.
    nonisolated static func folderPopupLayout(
        appCount: Int,
        sourceFrame: NSRect?,
        containerWidth: CGFloat,
        visibleOriginY: CGFloat,
        visibleHeight: CGFloat,
        pitch: CGFloat = 94,
        spacing: CGFloat = 6
    ) -> FolderPopupLayout {
        let outerMarginX: CGFloat = 12
        let outerMarginY: CGFloat = 14
        let padX: CGFloat = 12
        let padTop: CGFloat = 6
        let padBottom: CGFloat = 12
        let headerHeight = Self.popupHeaderHeight

        let desiredColumns: Int = switch appCount {
        case ...3: 3
        case 4...12: 4
        case 13...24: 5
        default: 6
        }

        let maxWidth = max(180, containerWidth - outerMarginX * 2)
        let maxFittingColumns = max(1, Int((maxWidth - padX * 2 + spacing) / pitch))
        let columns = min(desiredColumns, maxFittingColumns)
        let cellPitch = min(pitch, max(60, (maxWidth - padX * 2 + spacing) / CGFloat(columns)))
        let folderWidth = min(maxWidth, CGFloat(columns) * cellPitch - spacing + padX * 2)

        let rows = max(1, Int(ceil(Double(max(1, appCount)) / Double(columns))))
        let contentHeight = padTop + CGFloat(rows) * cellPitch - spacing + padBottom
        let naturalHeight = headerHeight + contentHeight

        let safeVisibleHeight = max(headerHeight + 60, visibleHeight - outerMarginY * 2)
        let maxPopupHeight = max(headerHeight + 60, min(floor(visibleHeight * 0.76), safeVisibleHeight))
        let needsScroll = naturalHeight > maxPopupHeight + 0.5
        let folderHeight = needsScroll ? maxPopupHeight : naturalHeight
        let viewportHeight = max(1, folderHeight - headerHeight)

        let sourceCenter = sourceFrame.map { NSPoint(x: $0.midX, y: $0.midY) }
            ?? NSPoint(x: containerWidth / 2, y: visibleOriginY + visibleHeight / 2)
        let minX = outerMarginX
        let maxX = max(outerMarginX, containerWidth - folderWidth - outerMarginX)
        let clampedX = min(maxX, max(minX, sourceCenter.x - folderWidth / 2)).rounded()

        let minY = max(outerMarginY, visibleOriginY + outerMarginY)
        let maxY = max(minY, visibleOriginY + visibleHeight - folderHeight - outerMarginY)
        let clampedY = min(maxY, max(minY, sourceCenter.y - folderHeight / 2)).rounded()

        let frame = NSRect(
            x: clampedX,
            y: clampedY,
            width: folderWidth.rounded(),
            height: folderHeight.rounded())
        let anchorX = min(1, max(0, (sourceCenter.x - frame.minX) / max(1, frame.width)))
        let anchorY = min(1, max(0, (sourceCenter.y - frame.minY) / max(1, frame.height)))

        return FolderPopupLayout(
            columns: columns,
            rows: rows,
            cellPitch: cellPitch,
            headerHeight: headerHeight,
            contentHeight: contentHeight,
            viewportHeight: viewportHeight,
            frame: frame,
            needsScroll: needsScroll,
            anchorNormalized: CGPoint(x: anchorX, y: anchorY))
    }

    /// Animates frame transitions for reused tiles on the next layout pass (e.g. folder resize),
    /// leaving live window resizes and filter switches instantaneous.
    func animateNextLayoutChange() {
        animateNextLayout = true
    }

    private struct RootTileSignature: Equatable {
        var item: LauncherItem
        var resolvedPaths: [String?]
        var folderStyle: LauncherFolderStyle?
        var compactMode: Bool
        var folderSize: NSSize?
        var scale: CGFloat
        var iconRevision: UInt64
    }

    func configure(
        items: [LauncherItem],
        catalog: [CatalogEntry],
        folderID: UUID?,
        width: CGFloat,
        height: CGFloat,
        visibleOriginY: CGFloat = 0,
        positions: [UUID: LauncherGridPoint] = [:],
        savedColumns: Int? = nil
    ) {
        guard !isDragging else { return }
        let iconRevision = IconService.shared.revision
        let iconsChanged = lastIconRevision != iconRevision
        lastIconRevision = iconRevision
        let catalogChanged = catalog != cachedCatalog
        if catalogChanged {
            cachedCatalog = catalog
            catalogIndex = LauncherCatalogIndex(catalog)
        }
        self.items = items
        self.folderID = folderID
        self.rootPositions = positions
        self.savedGridColumns = savedColumns
        syncViews(width: width, minimumHeight: height, visibleOriginY: visibleOriginY, catalogChanged: catalogChanged || iconsChanged)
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
        rootGridMetrics = (columns, cell, left)

        let rootLayout: [LauncherGridPlacement]
        if let cached = cachedRootLayout,
           cached.columns == columns,
           cached.items == items,
           cached.positions == rootPositions,
           cached.savedColumns == savedGridColumns {
            rootLayout = cached.placements
        } else {
            let computed = LauncherGridSolver.resolvePlacements(
                items: items,
                positions: rootPositions,
                savedColumns: savedGridColumns,
                columns: columns)
            cachedRootLayout = (items, rootPositions, savedGridColumns, columns, computed)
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
        let isFreshFolderOpen = openedFolder != nil && openedFolder?.id != lastAnimatedFolderID
        if openedFolder != nil {
            let bg = rootBackground ?? LauncherGridBackground(frame: NSRect(x: 0, y: 0, width: width, height: rootHeight))
            bg.frame = NSRect(x: 0, y: 0, width: width, height: rootHeight)
            if !isFreshFolderOpen {
                bg.alphaValue = Self.dimmedRootAlpha
            }
            if bg.superview !== self { addSubview(bg) }
            rootBackground = bg
            rootHost = bg
        } else {
            rootHost = self
        }

        let shouldAnimateReflow = animateNextLayout && !isDragging && openedFolder == nil
            && lastLayoutColumns == columns && lastLayoutColumns > 0
        animateNextLayout = false
        lastLayoutColumns = columns

        let scale = window?.backingScaleFactor ?? 2
        let liveIDs = Set(items.map(\.id))
        for staleID in Array(rootTileViews.keys) where !liveIDs.contains(staleID) {
            rootTileViews.removeValue(forKey: staleID)?.removeFromSuperview()
            rootTileSignatures.removeValue(forKey: staleID)
        }

        var animatedMoves: [(NSView, NSRect)] = []
        for (item, target) in zip(items, rootTargets) {
            let sig = tileSignature(for: item, frame: target.frame, scale: scale)
            let tileView: NSView
            let reused: Bool
            if let existing = rootTileViews[item.id], rootTileSignatures[item.id] == sig {
                tileView = existing
                reused = true
            } else {
                rootTileViews[item.id]?.removeFromSuperview()
                switch item {
                case .app(let app): tileView = appTile(app, frame: target.frame)
                case .folder(let folder): tileView = folderTile(folder, frame: target.frame)
                }
                rootTileViews[item.id] = tileView
                rootTileSignatures[item.id] = sig
                reused = false
            }
            if tileView.superview !== rootHost { rootHost.addSubview(tileView) }
            if tileView.frame != target.frame {
                if shouldAnimateReflow && reused {
                    animatedMoves.append((tileView, target.frame))
                } else {
                    tileView.frame = target.frame
                }
            }
        }
        if !animatedMoves.isEmpty {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.reflowAnimationDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                context.allowsImplicitAnimation = true
                for (view, targetFrame) in animatedMoves {
                    view.animator().frame = targetFrame
                }
            }
        }

        if let folder = openedFolder {
            let sourceFrame = rootTargets.first(where: { $0.id == folder.id })?.frame
            let popup = Self.folderPopupLayout(
                appCount: folder.apps.count,
                sourceFrame: sourceFrame,
                containerWidth: width,
                visibleOriginY: visibleOriginY,
                visibleHeight: minimumHeight,
                pitch: pitch,
                spacing: spacing)
            folderArea = popup.frame
            // Keep the outer desktop height unchanged: oversized folders scroll internally instead
            // of stretching the main desktop canvas.
            let totalHeight = max(minimumHeight, rootHeight)

            let reuseFolder = !catalogChanged
                && cachedFolderOverlay?.id == folder.id
                && cachedFolderOverlay?.folder == folder
                && abs((cachedFolderOverlay?.width ?? -1) - width) < 0.5
                && abs((cachedFolderOverlay?.minimumHeight ?? -1) - minimumHeight) < 0.5
                && abs((cachedFolderOverlay?.visibleOriginY ?? -1) - visibleOriginY) < 0.5
                && cachedFolderOverlay?.sourceFrame == sourceFrame
                && folderForeground?.superview === self

            if !reuseFolder {
                if cachedFolderOverlay?.id == folder.id, let existingScroll = folderScrollView {
                    savedFolderScrollOriginY = existingScroll.contentView.bounds.origin.y
                } else if cachedFolderOverlay?.id != folder.id {
                    savedFolderScrollOriginY = 0
                }

                folderForeground?.removeFromSuperview()
                targets = []
                folderItemViews = [:]
                folderScrollView = nil
                folderDocumentView = nil

                let foreground = LauncherGridContainer(frame: NSRect(x: 0, y: 0, width: width, height: totalHeight))
                if let bg = rootBackground {
                    addSubview(foreground, positioned: .above, relativeTo: bg)
                } else {
                    addSubview(foreground)
                }
                folderForeground = foreground

                // Outer shadow host (`masksToBounds = false`) keeps the drop shadow unclipped while
                // the inner visual-effect card clips its rounded corners cleanly.
                let shadowHost = LauncherFlippedView(frame: folderArea)
                shadowHost.wantsLayer = true
                shadowHost.layer?.masksToBounds = false
                shadowHost.layer?.shadowColor = NSColor.black.cgColor
                shadowHost.layer?.shadowOpacity = 0.34
                shadowHost.layer?.shadowRadius = 20
                shadowHost.layer?.shadowOffset = CGSize(width: 0, height: 6)
                shadowHost.layer?.shadowPath = CGPath(
                    roundedRect: shadowHost.bounds, cornerWidth: 18, cornerHeight: 18, transform: nil)
                foreground.addSubview(shadowHost)

                let card = NSVisualEffectView(frame: shadowHost.bounds)
                card.material = .popover
                card.blendingMode = .withinWindow
                card.state = .active
                card.wantsLayer = true
                card.layer?.cornerRadius = 18
                card.layer?.masksToBounds = true
                card.layer?.borderWidth = 1
                shadowHost.addSubview(card)

                let tintOverlay = NSView(frame: card.bounds)
                tintOverlay.wantsLayer = true
                card.addSubview(tintOverlay)

                effectiveAppearance.performAsCurrentDrawingAppearance {
                    card.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
                    tintOverlay.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.55).cgColor
                }

                let popupContent = LauncherFlippedView(frame: card.bounds)
                card.addSubview(popupContent)

                // Embedded header: clickable folder title (triggers rename) + lightweight close button.
                let titleButton = LauncherActionButton(frame: NSRect(
                    x: 14, y: 5, width: max(40, folderArea.width - 52), height: popup.headerHeight - 10))
                titleButton.title = folder.title
                titleButton.alignment = .left
                titleButton.font = .systemFont(ofSize: 14, weight: .semibold)
                titleButton.contentTintColor = .labelColor
                titleButton.cell?.lineBreakMode = .byTruncatingTail
                titleButton.isBordered = false
                titleButton.refusesFirstResponder = true
                titleButton.toolTip = String(localized: "Rename Folder")
                titleButton.setAccessibilityLabel(folder.title)
                titleButton.onPress = { [weak self] in self?.onRenameFolder?(folder) }
                popupContent.addSubview(titleButton)

                let closeButton = LauncherActionButton(frame: NSRect(
                    x: folderArea.width - 34, y: 6, width: 26, height: 26))
                closeButton.image = NSImage(
                    systemSymbolName: "xmark.circle.fill",
                    accessibilityDescription: String(localized: "Close"))?
                    .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
                closeButton.imagePosition = .imageOnly
                closeButton.isBordered = false
                closeButton.contentTintColor = .secondaryLabelColor
                closeButton.refusesFirstResponder = true
                closeButton.toolTip = String(localized: "Close")
                closeButton.setAccessibilityLabel(String(localized: "Close"))
                closeButton.onPress = { [weak self] in self?.onCloseFolder?() }
                popupContent.addSubview(closeButton)

                let divider = NSView(frame: NSRect(
                    x: 12, y: popup.headerHeight - 1, width: max(0, folderArea.width - 24), height: 1))
                divider.wantsLayer = true
                divider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
                popupContent.addSubview(divider)

                // Independent vertical scroll view for folder icons (no horizontal scroll).
                let scrollFrame = NSRect(
                    x: 0, y: popup.headerHeight, width: folderArea.width, height: popup.viewportHeight)
                let scroll = LauncherFolderScrollView(frame: scrollFrame)
                scroll.drawsBackground = false
                scroll.hasVerticalScroller = popup.needsScroll
                scroll.hasHorizontalScroller = false
                scroll.autohidesScrollers = true
                scroll.scrollerStyle = .overlay
                scroll.borderType = .noBorder
                scroll.automaticallyAdjustsContentInsets = false
                scroll.contentInsets = NSEdgeInsetsZero

                let docHeight = max(popup.viewportHeight, popup.contentHeight)
                let docView = LauncherFlippedView(frame: NSRect(x: 0, y: 0, width: folderArea.width, height: docHeight))
                scroll.documentView = docView
                popupContent.addSubview(scroll)
                folderScrollView = scroll
                folderDocumentView = docView

                if folder.apps.isEmpty {
                    let placeholderSide: CGFloat = 48
                    let emptyView = NSImageView(frame: NSRect(
                        x: (folderArea.width - placeholderSide) / 2,
                        y: (docHeight - placeholderSide) / 2,
                        width: placeholderSide,
                        height: placeholderSide))
                    emptyView.image = emptyFolderIcon(size: placeholderSide)
                    emptyView.alphaValue = 0.55
                    docView.addSubview(emptyView)
                } else {
                    let placements = LauncherGridLayout.place(
                        folder.apps.map(LauncherItem.app), columns: popup.columns)
                    let contentSpanWidth = CGFloat(popup.columns) * popup.cellPitch - spacing
                    let origin = NSPoint(
                        x: max(12, ((folderArea.width - contentSpanWidth) / 2).rounded()),
                        y: 6)
                    for placement in placements {
                        guard let app = folder.apps.first(where: { $0.id == placement.id }) else { continue }
                        let tileFrame = rect(placement, origin: origin, pitch: popup.cellPitch)
                        targets.append(Target(id: app.id, frame: tileFrame))
                        let tile = appTile(app, frame: tileFrame)
                        folderItemViews[app.id] = tile
                        docView.addSubview(tile)
                    }
                }

                let maxScrollY = max(0, docHeight - popup.viewportHeight)
                let restoredY = min(maxScrollY, max(0, savedFolderScrollOriginY))
                if restoredY > 0 {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: restoredY))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }

                cachedFolderOverlay = (folder.id, folder, width, minimumHeight, visibleOriginY, sourceFrame)

                if isFreshFolderOpen {
                    lastAnimatedFolderID = folder.id
                    if let bg = rootBackground {
                        bg.alphaValue = 1
                        NSAnimationContext.runAnimationGroup { context in
                            context.duration = Self.popupOpenDuration
                            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                            bg.animator().alphaValue = Self.dimmedRootAlpha
                        }
                    }
                    if let layer = shadowHost.layer {
                        let ax = popup.anchorNormalized.x * shadowHost.bounds.width
                        let ay = popup.anchorNormalized.y * shadowHost.bounds.height
                        var startTransform = CATransform3DIdentity
                        startTransform = CATransform3DTranslate(startTransform, ax, ay, 0)
                        startTransform = CATransform3DScale(startTransform, 0.86, 0.86, 1)
                        startTransform = CATransform3DTranslate(startTransform, -ax, -ay, 0)

                        let scaleAnim = CABasicAnimation(keyPath: "transform")
                        scaleAnim.fromValue = NSValue(caTransform3D: startTransform)
                        scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                        scaleAnim.duration = Self.popupOpenDuration
                        scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

                        let opacityAnim = CABasicAnimation(keyPath: "opacity")
                        opacityAnim.fromValue = 0.0
                        opacityAnim.toValue = 1.0
                        opacityAnim.duration = Self.popupOpenDuration
                        opacityAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

                        layer.add(scaleAnim, forKey: "popupScale")
                        layer.add(opacityAnim, forKey: "popupOpacity")
                    }
                }
            } else {
                folderForeground?.frame = NSRect(x: 0, y: 0, width: width, height: totalHeight)
            }
            let targetSize = NSSize(width: width, height: totalHeight)
            if frame.size != targetSize { setFrameSize(targetSize) }
        } else {
            folderForeground?.removeFromSuperview()
            folderForeground = nil
            folderScrollView = nil
            folderDocumentView = nil
            folderItemViews = [:]
            cachedFolderOverlay = nil
            lastAnimatedFolderID = nil
            savedFolderScrollOriginY = 0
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
                folderStyle: nil,
                compactMode: false,
                folderSize: nil,
                scale: scale,
                iconRevision: IconService.shared.revision)
        case .folder(let folder):
            let compact = folder.style == .small1x1 || frame.width < pitch * 1.5
            let paths = folder.apps.map { $0.resolve(in: catalogIndex)?.url?.standardizedFileURL.path }
            let size = compact ? nil : NSSize(width: frame.width.rounded(), height: frame.height.rounded())
            return RootTileSignature(
                item: item,
                resolvedPaths: paths,
                folderStyle: folder.style,
                compactMode: compact,
                folderSize: size,
                scale: scale,
                iconRevision: IconService.shared.revision)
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

    private func folderTile(_ folder: LauncherFolder, frame: NSRect) -> NSView {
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

    /// Center 50% × 50% merge hitbox inside a target tile, cleanly separating intentional folder
    /// creation / merge from outer edge push-away zones.
    nonisolated static func mergeZoneRect(for frame: NSRect) -> NSRect {
        frame.insetBy(dx: frame.width * 0.25, dy: frame.height * 0.25)
    }

    private func start(_ id: UUID, event: NSEvent) {
        guard allowsReordering else { return }
        landingGhost?.removeFromSuperview()
        landingGhost = nil
        dragStart = convert(event.locationInWindow, from: nil)
        dragGrabOffset = nil
        if folderID == nil, let placement = currentRootPlacement(for: id) {
            let frame = rootRect(for: placement)
            dragGrabOffset = NSPoint(x: dragStart.x - frame.minX, y: dragStart.y - frame.minY)
        }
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

    private func isRootFolder(_ id: UUID) -> Bool {
        items.contains {
            if case .folder(let folder) = $0 { return folder.id == id }
            return false
        }
    }

    private func rootRect(for placement: LauncherGridPlacement) -> NSRect {
        let (_, cell, left) = rootGridMetrics
        return NSRect(
            x: left + CGFloat(placement.column) * cell,
            y: 12 + CGFloat(placement.row) * cell,
            width: CGFloat(placement.width) * cell - spacing,
            height: CGFloat(placement.height) * cell - spacing)
    }

    private func targetGridPoint(forSpan span: (columns: Int, rows: Int), at point: NSPoint) -> LauncherGridPoint {
        let (columns, cell, left) = rootGridMetrics
        guard cell > 0 else { return LauncherGridPoint(column: 0, row: 0) }
        let w = min(columns, max(1, span.columns))
        let h = max(1, span.rows)
        let offset = dragGrabOffset ?? NSPoint(x: CGFloat(w) * cell / 2, y: CGFloat(h) * cell / 2)
        let col = max(0, min(columns - w, Int(round((point.x - left - offset.x) / cell))))
        let row = min(LauncherGridPoint.maximumRows - h,
                      max(0, Int(round((point.y - 12 - offset.y) / cell))))
        return LauncherGridPoint(column: col, row: row)
    }

    private func rootSpan(for id: UUID) -> (columns: Int, rows: Int) {
        items.first(where: { $0.id == id })?.span ?? (1, 1)
    }

    private func currentRootPlacement(for id: UUID) -> LauncherGridPlacement? {
        cachedRootLayout?.placements.first(where: { $0.id == id })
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
        guard allowsReordering else { return }
        let point = convert(event.locationInWindow, from: nil)
        if draggedID == nil {
            guard hypot(point.x - dragStart.x, point.y - dragStart.y) > 6 else { return }
            dragSessionID &+= 1
            draggedID = id
            dragStartHeight = frame.height
            dragStartBackgroundHeight = rootBackground?.frame.height
            dragStartPlacements = cachedRootLayout?.placements ?? []
            previewPlacements = dragStartPlacements
            pendingReflowTarget = nil
            onDragging?(true)
            if folderID == nil, let tile = rootTileViews[id] {
                hiddenDraggedTile = tile
                hiddenDraggedTileAlpha = tile.alphaValue
                // Use alphaValue = 0 instead of isHidden = true: hiding the tracking view (or its
                // ancestor) causes AppKit to immediately abort mouseDragged/mouseUp delivery.
                tile.alphaValue = 0
            } else if folderID != nil, let tile = folderItemViews[id] {
                hiddenDraggedTile = tile
                hiddenDraggedTileAlpha = tile.alphaValue
                tile.alphaValue = 0
            }
            // Slightly enlarged (1.06×) ghost with soft drop shadow following the pointer.
            let ghostSide: CGFloat = (56 * 1.06).rounded()
            let ghost = LauncherDragGhost(frame: NSRect(
                x: point.x - ghostSide / 2,
                y: point.y - ghostSide / 2,
                width: ghostSide,
                height: ghostSide))
            ghost.image = dragGhostImage(for: id)
            ghost.imageScaling = .scaleProportionallyUpOrDown
            ghost.wantsLayer = true
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
            ghost.shadow = shadow
            ghost.alphaValue = 0.94
            addSubview(ghost)
            self.ghost = ghost

            let indicator = NSView()
            indicator.wantsLayer = true
            indicator.isHidden = true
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
                guard let self, self.draggedID == id else { return }
                self.outsideArmed = true
                self.rootBackground?.alphaValue = 1
                self.folderForeground?.alphaValue = 0
                self.outsideWork = nil
                self.updateDragTarget(id: id, point: self.lastDragPoint)
            }
            outsideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        } else if !rawOutside && !outsideArmed {
            // Only cancel arming if the user moved back in before the 280ms commit threshold.
            // Once armed (`outsideArmed == true`), stay latched in desktop drop mode so the
            // expanded folder never pops back up while aiming beside the folder.
            outsideWork?.cancel()
            outsideWork = nil
        }
        updateDragTarget(id: id, point: point)
        if folderID != nil && !outsideArmed {
            folderDocumentView?.autoscroll(with: event)
        } else {
            autoscroll(with: event)
        }
    }

    /// Evaluates whether a drag from an open folder is committed to dropping onto the desktop.
    /// Once `outsideArmed` latches, it remains true even if the pointer moves back over the area
    /// previously covered by the expanded folder overlay.
    nonisolated static func shouldDropOutsideFolder(
        folderOpen: Bool, pointInsideFolder: Bool, outsideArmed: Bool
    ) -> Bool {
        _ = pointInsideFolder
        return folderOpen && outsideArmed
    }

    private func currentRootTargetsForHitTest() -> [Target] {
        let active = previewPlacements ?? dragStartPlacements
        return active.map { Target(id: $0.id, frame: rootRect(for: $0)) }
    }

    private func scheduleLiveReflow(draggedID: UUID, to target: LauncherGridPoint, fromBase base: [LauncherGridPlacement]) {
        guard target != pendingReflowTarget else { return }
        reflowWork?.cancel()
        pendingReflowTarget = target
        let session = dragSessionID
        let cols = rootGridMetrics.columns
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.dragSessionID == session, self.draggedID == draggedID else { return }
            let solved = LauncherGridSolver.solveMove(
                draggedID: draggedID,
                to: target,
                in: base,
                columns: cols)
            self.applyPreviewPlacements(solved, draggedID: draggedID, animated: true)
        }
        reflowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reflowDebounceDelay, execute: work)
    }

    private func applyPreviewPlacements(
        _ next: [LauncherGridPlacement],
        draggedID: UUID,
        animated: Bool
    ) {
        guard next != previewPlacements else { return }
        previewPlacements = next

        let cell = rootGridMetrics.cell
        let neededHeight = CGFloat(next.map { $0.row + $0.height }.max() ?? 1) * cell + 24
        if neededHeight > frame.height {
            setFrameSize(NSSize(width: frame.width, height: neededHeight))
            if let bg = rootBackground, bg.frame.height < neededHeight {
                bg.frame.size.height = neededHeight
            }
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.reflowAnimationDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                context.allowsImplicitAnimation = true
                for placement in next where placement.id != draggedID {
                    guard let tile = rootTileViews[placement.id] else { continue }
                    let targetFrame = rootRect(for: placement)
                    if tile.frame != targetFrame {
                        tile.animator().frame = targetFrame
                    }
                }
            }
        } else {
            for placement in next where placement.id != draggedID {
                guard let tile = rootTileViews[placement.id] else { continue }
                let targetFrame = rootRect(for: placement)
                if tile.frame != targetFrame {
                    tile.frame = targetFrame
                }
            }
        }
    }

    private func basePlacementsForFolderDragOut(appID: UUID) -> [LauncherGridPlacement] {
        let existing = dragStartPlacements
        if existing.contains(where: { $0.id == appID }) { return existing }
        let maxRow = existing.map { $0.row + $0.height }.max() ?? 0
        return existing + [LauncherGridPlacement(id: appID, column: 0, row: maxRow, width: 1, height: 1)]
    }

    private func updateDragTarget(id: UUID, point: NSPoint) {
        let rawOutside = folderID != nil && !folderArea.contains(point)
        if rawOutside && !outsideArmed {
            // Waiting for the 280ms arming delay before committing to a desktop drop-out: keep the
            // visual indicator hidden so preview and drop behaviour never disagree.
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            reflowWork?.cancel()
            pendingReflowTarget = nil
            indicator?.isHidden = true
            return
        }

        // Case 1: Dragging a folder at desktop root (never merges; always live 2D push-away).
        if folderID == nil && isRootFolder(id) {
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            let span = rootSpan(for: id)
            let gridPt = targetGridPoint(forSpan: span, at: point)
            let w = min(rootGridMetrics.columns, max(1, span.columns))
            let preview = LauncherGridPlacement(id: id, column: gridPt.column, row: gridPt.row, width: w, height: span.rows)
            let origin = dragStartPlacements.first(where: { $0.id == id })
            let unchanged = origin?.column == gridPt.column && origin?.row == gridPt.row
            updateSlotIndicator(for: preview, unchanged: unchanged)
            scheduleLiveReflow(draggedID: id, to: gridPt, fromBase: dragStartPlacements)
            return
        }

        // Case 2: Dragging an app out of an open folder onto the desktop.
        let outside = Self.shouldDropOutsideFolder(
            folderOpen: folderID != nil,
            pointInsideFolder: folderArea.contains(point),
            outsideArmed: outsideArmed)
        if outside {
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            let gridPt = targetGridPoint(forSpan: (1, 1), at: point)
            let preview = LauncherGridPlacement(id: id, column: gridPt.column, row: gridPt.row, width: 1, height: 1)
            updateSlotIndicator(for: preview, unchanged: false)
            scheduleLiveReflow(draggedID: id, to: gridPt, fromBase: basePlacementsForFolderDragOut(appID: id))
            return
        }

        // Case 3: Dragging a 1×1 app at desktop root — separate center 50%×50% merge zone from
        // outer edge push-away zone.
        if folderID == nil && isRootApp(id) {
            let liveTargets = currentRootTargetsForHitTest()
            let mergeHit = liveTargets.first { candidate in
                candidate.id != id && Self.mergeZoneRect(for: candidate.frame).contains(point)
            }
            if let mergeHit {
                // Inside center 50%×50% merge zone: cancel pending push-away reflow so the target
                // tile does not dodge while the user pauses to merge.
                reflowWork?.cancel()
                pendingReflowTarget = nil
                if mergeHit.id != hoverID {
                    mergeWork?.cancel()
                    mergeArmed = false
                    hoverID = mergeHit.id
                    hoverSince = Date()
                    let session = dragSessionID
                    let targetID = mergeHit.id
                    let targetFrame = mergeHit.frame
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, self.dragSessionID == session,
                              self.draggedID == id, self.hoverID == targetID else { return }
                        self.mergeArmed = true
                        self.updateMergeIndicator(for: targetFrame)
                    }
                    mergeWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.mergeDwellDelay, execute: work)
                }
                if mergeArmed {
                    updateMergeIndicator(for: mergeHit.frame)
                } else {
                    let gridPt = targetGridPoint(forSpan: (1, 1), at: point)
                    let origin = dragStartPlacements.first(where: { $0.id == id })
                    let preview = LauncherGridPlacement(id: id, column: gridPt.column, row: gridPt.row, width: 1, height: 1)
                    updateSlotIndicator(for: preview, unchanged: origin?.column == gridPt.column && origin?.row == gridPt.row)
                }
                return
            }

            // Outside merge zone: cancel merge timer and run debounced 2D live push-away.
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            let gridPt = targetGridPoint(forSpan: (1, 1), at: point)
            let origin = dragStartPlacements.first(where: { $0.id == id })
            let unchanged = origin?.column == gridPt.column && origin?.row == gridPt.row
            let preview = LauncherGridPlacement(id: id, column: gridPt.column, row: gridPt.row, width: 1, height: 1)
            updateSlotIndicator(for: preview, unchanged: unchanged)
            scheduleLiveReflow(draggedID: id, to: gridPt, fromBase: dragStartPlacements)
            return
        }

        // Case 4: Reordering inside an open folder pop-up (in internal scroll document coordinates).
        let docPoint = folderDocumentView.map { $0.convert(point, from: self) } ?? point
        let resolved = Self.resolveDropTarget(at: docPoint, in: targets, excluding: id, spacing: spacing)
        if let resolved {
            var indicatorFrame = folderDocumentView.map { convert(resolved.target.frame, from: $0) }
                ?? resolved.target.frame
            if let scroll = folderScrollView {
                let clipRect = convert(scroll.bounds, from: scroll)
                indicatorFrame = indicatorFrame.intersection(clipRect)
            }
            if !indicatorFrame.isNull && indicatorFrame.width > 4 && indicatorFrame.height > 4 {
                updateSlotIndicatorFrame(indicatorFrame, unchanged: false)
            } else {
                indicator?.isHidden = true
            }
        } else {
            indicator?.isHidden = true
        }
    }

    private func updateSlotIndicator(for placement: LauncherGridPlacement?, unchanged: Bool) {
        guard let placement else {
            indicator?.isHidden = true
            return
        }
        updateSlotIndicatorFrame(rootRect(for: placement), unchanged: unchanged)
    }

    private func updateSlotIndicatorFrame(_ frame: NSRect, unchanged: Bool) {
        guard let indicator else { return }
        indicator.isHidden = false
        indicator.frame = frame
        indicator.layer?.cornerRadius = 13
        indicator.layer?.borderWidth = unchanged ? 1.2 : 1.5
        indicator.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(unchanged ? 0.35 : 0.60).cgColor
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(unchanged ? 0.07 : 0.14).cgColor
    }

    private func updateMergeIndicator(for frame: NSRect) {
        guard let indicator else { return }
        indicator.isHidden = false
        indicator.frame = frame
        indicator.layer?.cornerRadius = 13
        indicator.layer?.borderWidth = 2.5
        indicator.layer?.borderColor = NSColor.controlAccentColor.cgColor
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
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

        // Release on desktop root for a folder.
        if folderID == nil && isRootFolder(id) {
            let span = rootSpan(for: id)
            let gridPt = targetGridPoint(forSpan: span, at: point)
            let cols = rootGridMetrics.columns
            let solved = LauncherGridSolver.solveMove(
                draggedID: id, to: gridPt, in: dragStartPlacements, columns: cols)
            let origin = dragStartPlacements.first(where: { $0.id == id })
            let unchanged = origin?.column == gridPt.column && origin?.row == gridPt.row
            completeRootLanding(
                id: id,
                solved: unchanged ? dragStartPlacements : solved,
                drop: unchanged ? nil : Drop(
                    target: nil, merge: false, after: false, outsideFolder: false,
                    gridTarget: gridPt, gridColumns: cols, solvedPlacements: solved))
            return true
        }

        // Release after dragging out of an open folder onto desktop.
        let outside = Self.shouldDropOutsideFolder(
            folderOpen: folderID != nil,
            pointInsideFolder: folderArea.contains(point),
            outsideArmed: outsideArmed)
        if outside {
            let gridPt = targetGridPoint(forSpan: (1, 1), at: point)
            let cols = rootGridMetrics.columns
            let solved = LauncherGridSolver.solveMove(
                draggedID: id, to: gridPt, in: basePlacementsForFolderDragOut(appID: id), columns: cols)
            completeRootLanding(
                id: id,
                solved: solved,
                drop: Drop(
                    target: nil, merge: false, after: false, outsideFolder: true,
                    gridTarget: gridPt, gridColumns: cols, solvedPlacements: solved))
            return true
        }

        // Release on desktop root for a 1×1 app (merge vs 2D move).
        if folderID == nil && isRootApp(id) {
            let liveTargets = currentRootTargetsForHitTest()
            let mergeTarget = liveTargets.first { candidate in
                candidate.id != id && Self.mergeZoneRect(for: candidate.frame).contains(point)
            }
            let shouldMerge = mergeTarget != nil
                && hoverID == mergeTarget?.id
                && (mergeArmed || Date().timeIntervalSince(hoverSince) >= Self.mergeDwellDelay)
            if shouldMerge, let targetID = mergeTarget?.id {
                let targetFrame = mergeTarget!.frame
                completeMergeLanding(id: id, targetID: targetID, targetFrame: targetFrame)
                return true
            }
            let gridPt = targetGridPoint(forSpan: (1, 1), at: point)
            let cols = rootGridMetrics.columns
            let solved = LauncherGridSolver.solveMove(
                draggedID: id, to: gridPt, in: dragStartPlacements, columns: cols)
            let origin = dragStartPlacements.first(where: { $0.id == id })
            let unchanged = origin?.column == gridPt.column && origin?.row == gridPt.row
            completeRootLanding(
                id: id,
                solved: unchanged ? dragStartPlacements : solved,
                drop: unchanged ? nil : Drop(
                    target: nil, merge: false, after: false, outsideFolder: false,
                    gridTarget: gridPt, gridColumns: cols, solvedPlacements: solved))
            return true
        }

        // Release inside an open folder pop-up.
        if let scroll = folderScrollView {
            savedFolderScrollOriginY = scroll.contentView.bounds.origin.y
        }
        let docPoint = folderDocumentView.map { $0.convert(point, from: self) } ?? point
        let resolved = Self.resolveDropTarget(at: docPoint, in: targets, excluding: id, spacing: spacing)
        guard let resolved else {
            cancelDrag()
            return true
        }
        cancelDrag()
        onDrop?(id, Drop(target: resolved.target.id, merge: false, after: resolved.after, outsideFolder: false))
        return true
    }

    private func completeRootLanding(
        id: UUID,
        solved: [LauncherGridPlacement],
        drop: Drop?
    ) {
        let target = solved.first(where: { $0.id == id }).map { rootRect(for: $0) }
        let needsReflowAnimation = solved != previewPlacements
        lastLandingUsedReflowAnimation = needsReflowAnimation
        applyPreviewPlacements(solved, draggedID: id, animated: needsReflowAnimation)
        commitLanding(id: id, solved: solved, drop: drop, target: target)
    }

    private func completeMergeLanding(id: UUID, targetID: UUID, targetFrame: NSRect) {
        let drop = Drop(target: targetID, merge: true, after: false, outsideFolder: false)
        commitLanding(id: id, solved: dragStartPlacements, drop: drop, target: targetFrame)
    }

    /// Commit on mouse-up. The remaining animation is a noninteractive overlay that can be
    /// discarded at any time, without changing the saved layout or preventing another drag.
    private func commitLanding(
        id: UUID, solved: [LauncherGridPlacement], drop: Drop?, target: NSRect?
    ) {
        outsideWork?.cancel()
        outsideWork = nil
        mergeWork?.cancel()
        mergeWork = nil
        reflowWork?.cancel()
        reflowWork = nil
        outsideArmed = false
        mergeArmed = false
        hoverID = nil

        let overlay = ghost
        finishLandingImmediately(id: id, solved: solved, drop: drop)
        guard let overlay, let target else { return }
        landingGhost?.removeFromSuperview()
        landingGhost = overlay
        addSubview(overlay)
        let destination = NSRect(
            x: target.midX - overlay.frame.width / 2,
            y: target.midY - overlay.frame.height / 2,
            width: overlay.frame.width, height: overlay.frame.height)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.landingAnimationDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            context.allowsImplicitAnimation = true
            overlay.animator().frame = destination
            overlay.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak overlay] in
            Task { @MainActor in
                guard let self, let overlay, self.landingGhost === overlay else { return }
                overlay.removeFromSuperview()
                self.landingGhost = nil
            }
        })
    }

    private func finishLandingImmediately(
        id: UUID,
        solved: [LauncherGridPlacement],
        drop: Drop?
    ) {
        if let tile = hiddenDraggedTile {
            if let placement = solved.first(where: { $0.id == id }) {
                tile.frame = rootRect(for: placement)
            }
            tile.alphaValue = hiddenDraggedTileAlpha
        }
        hiddenDraggedTile = nil
        hiddenDraggedTileAlpha = 1
        ghost?.removeFromSuperview()
        indicator?.removeFromSuperview()
        ghost = nil
        indicator = nil
        if drop?.outsideFolder != true {
            rootBackground?.alphaValue = Self.dimmedRootAlpha
            folderForeground?.alphaValue = 1
        }
        draggedID = nil
        dragGrabOffset = nil
        dragStartHeight = nil
        dragStartBackgroundHeight = nil
        dragStartPlacements = []
        previewPlacements = nil
        pendingReflowTarget = nil
        onDragging?(false)
        if let drop {
            onDrop?(id, drop)
        }
    }

    func cancelDrag() {
        let wasDragging = draggedID != nil
        landingGhost?.removeFromSuperview()
        landingGhost = nil
        dragSessionID &+= 1
        outsideWork?.cancel()
        outsideWork = nil
        mergeWork?.cancel()
        mergeWork = nil
        reflowWork?.cancel()
        reflowWork = nil
        pendingReflowTarget = nil
        outsideArmed = false
        mergeArmed = false
        hoverID = nil
        rootBackground?.alphaValue = Self.dimmedRootAlpha
        folderForeground?.alphaValue = 1

        let restorePlacements = dragStartPlacements
        let shouldRestore = !restorePlacements.isEmpty && previewPlacements != restorePlacements
        let restoreHeight = dragStartHeight
        let restoreBgHeight = dragStartBackgroundHeight
        let restoredTile = hiddenDraggedTile
        let restoredAlpha = hiddenDraggedTileAlpha
        hiddenDraggedTile = nil
        hiddenDraggedTileAlpha = 1
        draggedID = nil
        dragGrabOffset = nil
        dragStartHeight = nil
        dragStartBackgroundHeight = nil
        dragStartPlacements = []
        previewPlacements = nil
        ghost?.removeFromSuperview()
        indicator?.removeFromSuperview()
        ghost = nil
        indicator = nil

        if let restoreHeight, abs(frame.height - restoreHeight) > 0.5 {
            setFrameSize(NSSize(width: frame.width, height: restoreHeight))
        }
        if let restoreBgHeight, let bg = rootBackground, abs(bg.frame.height - restoreBgHeight) > 0.5 {
            bg.frame.size.height = restoreBgHeight
        }

        restoredTile?.alphaValue = restoredAlpha
        if shouldRestore {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.reflowAnimationDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                context.allowsImplicitAnimation = true
                for placement in restorePlacements {
                    guard let tile = rootTileViews[placement.id] else { continue }
                    let originFrame = rootRect(for: placement)
                    if tile.frame != originFrame {
                        tile.animator().frame = originFrame
                    }
                }
            }
        }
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

@MainActor
private final class LauncherDragGhost: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class LauncherFlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class LauncherActionButton: NSButton {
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
private final class LauncherFolderScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard hasVerticalScroller else { return }
        super.scrollWheel(with: event)
    }
}
