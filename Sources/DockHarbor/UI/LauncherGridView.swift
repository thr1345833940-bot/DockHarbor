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
    var items: [LauncherItem] = []
    var catalogIndex = LauncherCatalogIndex([])
    var folderID: UUID?
    var targets: [Target] = []
    var rootTargets: [Target] = []
    var folderArea = NSRect.zero
    var draggedID: UUID?
    var dragStart = NSPoint.zero
    var lastDragPoint = NSPoint.zero
    var hoverID: UUID?
    var hoverSince = Date.distantPast
    var ghost: NSImageView?
    var indicator: NSView?
    weak var hiddenDraggedTile: NSView?
    var hiddenDraggedTileAlpha: CGFloat = 1
    var dragStartPlacements: [LauncherGridPlacement] = []
    var previewPlacements: [LauncherGridPlacement]?
    var pendingReflowTarget: LauncherGridPoint?
    var reflowWork: DispatchWorkItem?
    weak var landingGhost: NSImageView?
    var dragGrabOffset: NSPoint?
    var dragStartHeight: CGFloat?
    var dragStartBackgroundHeight: CGFloat?
    var animateNextLayout = false
    var lastLayoutColumns = 0
    var dragSessionID: UInt64 = 0
    var rootGridMetrics: (columns: Int, cell: CGFloat, left: CGFloat) = (1, 94, 12)
    var rootBackground: LauncherGridBackground?
    var folderForeground: LauncherGridContainer?
    weak var folderScrollView: LauncherFolderScrollView?
    weak var folderDocumentView: LauncherFlippedView?
    var folderItemViews: [UUID: NSView] = [:]
    var lastAnimatedFolderID: UUID?
    var savedFolderScrollOriginY: CGFloat = 0
    var rootTileViews: [UUID: NSView] = [:]
    private var rootTileSignatures: [UUID: RootTileSignature] = [:]
    private weak var activeHoveredTile: (any LauncherHoverableTile)?
    var cachedRootLayout: (
        items: [LauncherItem],
        positions: [UUID: LauncherGridPoint],
        savedColumns: Int?,
        columns: Int,
        placements: [LauncherGridPlacement]
    )?
    var rootPositions: [UUID: LauncherGridPoint] = [:]
    var savedGridColumns: Int?
    var cachedCatalog: [CatalogEntry] = []
    var lastIconRevision: UInt64?
    var cachedFolderOverlay: (
        id: UUID,
        folder: LauncherFolder,
        width: CGFloat,
        minimumHeight: CGFloat,
        visibleOriginY: CGFloat,
        sourceFrame: NSRect?
    )?
    var outsideWork: DispatchWorkItem?
    var mergeWork: DispatchWorkItem?
    var outsideArmed = false
    var mergeArmed = false
    var density: LauncherGridDensity = .standard
    let pitch: CGFloat = 94
    let spacing: CGFloat = 6
    static let dimmedRootAlpha: CGFloat = 0.45
    nonisolated static let popupHeaderHeight: CGFloat = 38
    static let popupOpenDuration: TimeInterval = 0.18
    static let mergeDwellDelay: TimeInterval = 0.30
    static let reflowDebounceDelay: TimeInterval = 0.12
    static let reflowAnimationDuration: TimeInterval = 0.22
    static let landingAnimationDuration: TimeInterval = 0.16
    override var isFlipped: Bool { true }
    var isDragging: Bool { draggedID != nil }
    var currentColumns: Int { rootGridMetrics.columns }
    var currentFolderPopupFrame: NSRect { folderArea }
    var hasScrollableFolderPopup: Bool { folderScrollView?.hasVerticalScroller == true }
    var lastLandingUsedReflowAnimation = false
    var isMergeArmedForTesting: Bool { mergeArmed }
    var isOutsideArmedForTesting: Bool { outsideArmed }
    var scheduleDragWork: (TimeInterval, DispatchWorkItem) -> Void = {
        DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1)
    }
    var dragNow: () -> Date = { Date() }

    /// Animates frame transitions for reused tiles on the next layout pass (e.g. folder resize),
    /// leaving live window resizes and filter switches instantaneous.
    func animateNextLayoutChange() {
        animateNextLayout = true
    }

    private struct RootTileSignature: Equatable {
        var item: LauncherItem
        var resolvedPaths: [String?]
        var folderStyle: LauncherFolderStyle?
        var isLarge: Bool
        var density: LauncherGridDensity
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
        savedColumns: Int? = nil,
        density: LauncherGridDensity = .standard
    ) {
        guard !isDragging else { return }
        let densityChanged = self.density != density
        self.density = density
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
        syncViews(width: width, minimumHeight: height, visibleOriginY: visibleOriginY, catalogChanged: catalogChanged || iconsChanged || densityChanged)
    }

    private func syncViews(
        width: CGFloat,
        minimumHeight: CGFloat,
        visibleOriginY: CGFloat,
        catalogChanged: Bool
    ) {
        let width = max(1, width)
        let preferredColumns = density.columns
        let maxFitting = max(1, Int((width - 28) / 72))
        let columns = width >= 540 ? preferredColumns : min(preferredColumns, maxFitting)
        let cell = max(60, floor((width - 28) / CGFloat(columns)))
        let left = max(12, floor((width - CGFloat(columns) * cell) / 2))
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
        if isFreshFolderOpen {
            clearHoveredTile()
        }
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
            && lastLayoutColumns > 0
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
            let existing = rootTileViews[item.id]
            let previousFrame = existing?.frame
            var previousSignature = rootTileSignatures[item.id]
            previousSignature?.density = sig.density
            if let existing, rootTileSignatures[item.id] == sig {
                tileView = existing
            } else if let existing, previousSignature == sig, !sig.isLarge,
                      sig.folderStyle == nil || sig.compactMode,
                      updateSingleCellTile(existing, item: item) {
                tileView = existing
                rootTileSignatures[item.id] = sig
            } else {
                rootTileViews[item.id]?.removeFromSuperview()
                switch item {
                case .app(let app): tileView = appTile(app, frame: target.frame)
                case .folder(let folder): tileView = folderTile(folder, frame: target.frame)
                }
                rootTileViews[item.id] = tileView
                rootTileSignatures[item.id] = sig
                if shouldAnimateReflow, let previousFrame {
                    // New multi-cell contents are already laid out at the destination size.
                    // Animate their position from the previous origin without stretching children.
                    tileView.setFrameOrigin(previousFrame.origin)
                }
            }
            if tileView.superview !== rootHost { rootHost.addSubview(tileView) }
            if tileView.frame != target.frame {
                if shouldAnimateReflow && previousFrame != nil {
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

        syncFolderOverlay(
            openedFolder: openedFolder,
            width: width,
            minimumHeight: minimumHeight,
            rootHeight: rootHeight,
            visibleOriginY: visibleOriginY,
            catalogChanged: catalogChanged,
            isFreshFolderOpen: isFreshFolderOpen,
            rect: rect)
    }

    private func tileSignature(for item: LauncherItem, frame: NSRect, scale: CGFloat) -> RootTileSignature {
        switch item {
        case .app(let app):
            let large = app.isLarge == true && frame.width >= rootGridMetrics.cell * 1.5
            return RootTileSignature(
                item: item,
                resolvedPaths: [app.resolve(in: catalogIndex)?.url?.standardizedFileURL.path],
                folderStyle: nil,
                isLarge: large,
                density: density,
                compactMode: false,
                folderSize: large ? NSSize(width: frame.width.rounded(), height: frame.height.rounded()) : nil,
                scale: scale,
                iconRevision: IconService.shared.revision)
        case .folder(let folder):
            let compact = folder.style == .small1x1 || frame.width < rootGridMetrics.cell * 1.5
            let paths = folder.apps.map { $0.resolve(in: catalogIndex)?.url?.standardizedFileURL.path }
            let size = compact ? nil : NSSize(width: frame.width.rounded(), height: frame.height.rounded())
            return RootTileSignature(
                item: item,
                resolvedPaths: paths,
                folderStyle: folder.style,
                isLarge: false,
                density: density,
                compactMode: compact,
                folderSize: size,
                scale: scale,
                iconRevision: IconService.shared.revision)
        }
    }


    func handleTileHoverChange(_ tile: any LauncherHoverableTile, hovered: Bool) {
        if hovered {
            if activeHoveredTile !== tile {
                activeHoveredTile?.clearHover()
                activeHoveredTile = tile
            }
        } else if activeHoveredTile === tile {
            activeHoveredTile = nil
        }
    }

    func clearHoveredTile() {
        activeHoveredTile?.clearHover()
        activeHoveredTile = nil
    }

    override func mouseDown(with event: NSEvent) {
        if folderID != nil && !folderArea.contains(convert(event.locationInWindow, from: nil)) {
            onCloseFolder?()
        }
    }

}
