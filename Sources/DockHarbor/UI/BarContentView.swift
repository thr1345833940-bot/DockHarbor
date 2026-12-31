import HarborToolboxKit
import AppKit

@MainActor
protocol BarContentViewDelegate: AnyObject {
    func barContent(_ view: BarContentView, perform action: ClickAction, on item: DockItem)
    func barContent(_ view: BarContentView, stackMenuFor item: DockItem) -> NSMenu?
    /// - Returns: `true` if the launcher opened; `false` if this click dismissed an open one.
    func barContent(_ view: BarContentView, showLauncherAt anchor: NSRect, onDismiss: @escaping () -> Void) -> Bool
    /// - Returns: `true` if the hidden-apps drawer opened; `false` if this click dismissed an open one.
    func barContent(_ view: BarContentView, showHiddenAppsAt anchor: NSRect, onDismiss: @escaping () -> Void) -> Bool
    func barContent(_ view: BarContentView, menuFor item: DockItem) -> NSMenu
    func barContent(_ view: BarContentView, menuForBackgroundAt index: Int) -> NSMenu
    func barContent(_ view: BarContentView, didMove item: DockItem, toVisualIndex index: Int)
    func barContent(_ view: BarContentView, didDropFiles urls: [URL], on item: DockItem)
    func barContent(
        _ view: BarContentView, didDropFiles urls: [URL], into folder: URL, operation: FolderDrop.Operation)
    func barContent(_ view: BarContentView, didDropFiles urls: [URL], atVisualIndex index: Int)
    func barContent(_ view: BarContentView, didDragOutOfBar item: DockItem, at screenPoint: NSPoint)
    /// Disks dropped on the Trash, from Finder or from the bar's own cells.
    func barContent(_ view: BarContentView, eject volumes: [MountedVolume])
    /// Scrolling on `item` asks for a step through its app's windows. See `ScrollStep`.
    func barContent(_ view: BarContentView, stepWindowsOf item: DockItem, by step: Int)
    /// A file drag has rested on `item` for the spring-loading delay. See `SpringLoad`.
    func barContent(_ view: BarContentView, springOpen item: DockItem)
    /// A thumbnail of the window this cell stands for, or `nil` when there is none to be had —
    /// previews switched off, the permission missing, or the cell is not a window at all.
    func barContent(_ view: BarContentView, previewFor item: DockItem) async -> NSImage?
}

extension BarContentViewDelegate {
    func barContent(
        _ view: BarContentView, showHiddenAppsAt anchor: NSRect, onDismiss: @escaping () -> Void
    ) -> Bool {
        false
    }
}

/// The strip itself: background material, laid-out cells, insertion caret, drop handling.
final class BarContentView: NSView {
    weak var delegate: BarContentViewDelegate?

    private(set) var items: [DockItem] = []
    var settings = Settings()
    var metrics = BarMetrics(thickness: 32, settings: Settings())
    var scale: CGFloat = 2

    private let effectView = NSVisualEffectView()
    private let separatorLine = NSView()
    let caret = NSView()
    /// A slab behind each run of pinned launchers, so the group reads as one tray of shortcuts
    /// rather than as buttons that have lost their labels.
    private let pinTray = PinTrayView()
    var itemViews: [ItemView] = []
    private var hasConfigured = false
    private var labelWidthCache: [String: CGFloat] = [:]
    private var labelWidthFontSize: CGFloat = 0
    var cellLengths: [CGFloat] = []
    /// Position of each cell along the bar's long axis. Computed once per layout because the caret
    /// and the drop index both need it, and a full-width bar's trailing group breaks the assumption
    /// that cells simply follow one another.
    var cellOrigins: [CGFloat] = []
    /// Which row each cell landed in, and the cells each row holds. Both are wanted often enough —
    /// by the caret, the drop index and the pin tray — to be worth keeping rather than re-deriving.
    var cellRows: [Int] = []
    var rowRanges: [Range<Int>] = []
    var caretIndex: Int?
    var dropTargetView: ItemView?
    /// Whether `dropTargetView` is the Trash showing Eject, for a drag made only of disks.
    var dropTargetEjects = false
    var springLoad = SpringLoad()
    var springTimer: Timer?
    private var pulseTimer: Poll?
    private var clockTimer: Timer?
    let calendar = CalendarPopover()
    /// What the cells are annotated with, driven by `ModifierWatcher` — so it is set only while the
    /// chord is actually down.
    var overlay: BarOverlay? {
        didSet {
            guard overlay != oldValue else { return }
            applyOverlay()
        }
    }
    /// Processor and memory figures by process, refreshed while the activity overlay is up.
    var activity: [pid_t: ActivitySample] = [:] {
        didSet {
            guard overlay == .activity, activity != oldValue else { return }
            applyOverlay()
        }
    }
    /// What each cell is part-way through, keyed by `DockItem.progressKey`. Pushed to the cells
    /// directly rather than through a rebuild: a playing track moves the bar every second, and
    /// reassembling the whole strip at that rate to change one number would be absurd.
    var toolboxIndicator: ToolboxIndicator = .idle {
        didSet {
            guard toolboxIndicator != oldValue else { return }
            for view in itemViews where view.item.isAppsMenu { view.toolboxIndicator = toolboxIndicator }
        }
    }
    var progress: [String: ProgressReport] = [:] {
        didSet {
            guard progress != oldValue else { return }
            applyProgress()
        }
    }
    private var pulseStart = Date()
    let tooltip = HoverTooltip()

    /// Non-zero while a menu is open or a drag is running. Auto-hide waits it out; nothing is worse
    /// than the bar sliding away underneath an open context menu.
    var interactionDepth = 0
    /// Also while the bar has the keyboard, which is the same thing done without the pointer — and
    /// the pointer is then likely nowhere near the bar, which is exactly what auto-hide looks for.
    var isInteracting: Bool { interactionDepth > 0 || keyboardFocus != nil }

    /// The cell the keyboard is on, as an index into `items`, while the bar has the keyboard; nil the
    /// rest of the time. See §5.27.
    var keyboardFocus: Int?
    /// Asked to give the keyboard back — Escape. Which app it goes back to, and the panel's key
    /// status, are the window controller's business.
    var onLeaveKeyboard: (() -> Void)?
    /// What has been typed towards a name, and when the last of it was.
    var typed = ""
    var typedAt = Date.distantPast
    /// A pause longer than this starts a new name rather than continuing the last one.
    static let typingTimeout: TimeInterval = 1

    func beginInteraction() {
        // A menu or a drag is the user's attention; the label has served its purpose.
        tooltip.hide()
        interactionDepth += 1
    }
    func endInteraction() { interactionDepth = max(0, interactionDepth - 1) }

    override var isFlipped: Bool { false }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true

        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.material = .menu
        effectView.autoresizingMask = [.width, .height]
        addSubview(effectView)

        separatorLine.wantsLayer = true
        separatorLine.layer?.backgroundColor = NSColor.separatorColor.cgColor
        addSubview(separatorLine)

        pinTray.isHidden = true
        addSubview(pinTray)

        caret.wantsLayer = true
        caret.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        caret.layer?.cornerRadius = 1
        caret.isHidden = true
        addSubview(caret)

        registerForDraggedTypes([.dockharborItem, .fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Configuration

    /// Reconfigures the strip, updating only the subviews whose state changed.
    /// - Returns: `true` if layout geometry (length or item slots) may have changed.
    @discardableResult
    func configure(items sourceItems: [DockItem], settings: Settings, thickness: CGFloat, scale: CGFloat, availableLength: CGFloat? = nil) -> Bool {
        let nextMetrics = BarMetrics(thickness: thickness, settings: settings)
        let settingsChanged = !hasConfigured || self.settings != settings
        let metricsChanged = !hasConfigured || self.metrics != nextMetrics
        let scaleChanged = !hasConfigured || self.scale != scale
        // Fit with the same metrics and solver used by layout, per bar's screen length.
        let previousItems = self.items
        self.settings = settings
        self.metrics = nextMetrics
        if metricsChanged, labelWidthFontSize != nextMetrics.labelFontSize {
            labelWidthCache.removeAll(keepingCapacity: true)
            labelWidthFontSize = nextMetrics.labelFontSize
        }
        let items: [DockItem]
        if sourceItems.contains(where: \.isWindow), let availableLength {
            items = WindowTaskGrouping.fit(sourceItems,
                available: max(0, availableLength - 2 * metrics.endPadding),
                rows: metrics.rows, labelExtra: 30 * settings.barSize.multiplier,
                minimum: minimumLength, desired: desiredLength)
        } else {
            items = sourceItems
        }
        let itemsChanged = !hasConfigured || previousItems != items
        guard settingsChanged || metricsChanged || scaleChanged || itemsChanged else { return false }

        let layoutChanged = settingsChanged || metricsChanged || scaleChanged
            || Self.layoutSignatureDiffers(from: self.items, to: items, drawsLabels: settings.drawsLabels, fullSpan: settings.spanMode == .fullSpan)

        self.items = items
        self.settings = settings
        self.scale = scale
        self.metrics = nextMetrics
        hasConfigured = true

        if settingsChanged || metricsChanged {
            applyBackground()
            tooltip.appearance = settings.appearance.nsAppearance
            layer?.cornerRadius = metrics.cornerRadius
            layer?.maskedCorners = maskedCorners(for: settings.edge)
        }

        rebuildItemViews(clockNeedsRefresh: settingsChanged, forceIcons: metricsChanged || scaleChanged)
        syncPulse()
        if settingsChanged { syncClock() }
        if layoutChanged { needsLayout = true }
        return layoutChanged
    }

    private static func layoutSignatureDiffers(
        from old: [DockItem], to new: [DockItem], drawsLabels: Bool, fullSpan: Bool
    ) -> Bool {
        guard old.count == new.count else { return true }
        for (a, b) in zip(old, new) {
            if a.id != b.id
                || a.isRunning != b.isRunning
                || a.isPinLauncher != b.isPinLauncher
                || a.isSeparator != b.isSeparator
                || a.isClock != b.isClock
                || a.isOverflow != b.isOverflow
                || a.isTrash != b.isTrash
                || a.isVolume != b.isVolume {
                return true
            }
            if drawsLabels && !fullSpan && a.displayName != b.displayName {
                return true
            }
        }
        return false
    }

    /// Length along the bar's long axis if nothing constrained it. The window controller clamps this
    /// to the screen, and `layout()` then reflows the cells into whatever room they really got.
    ///
    /// With rows this is the longest of them rather than the sum of every cell: the bar only has to
    /// be as long as its longest row. `BarLayoutSolver.rows` needs no length to divide the cells up,
    /// which is what lets this be asked before there is one.
    var preferredLength: CGFloat {
        let desired = items.map(desiredLength)
        let longest = BarLayoutSolver.rows(
            minimums: items.map(minimumLength), desired: desired, rows: metrics.rows
        ).reduce(CGFloat.zero) { longest, row in
            max(longest, desired[row].reduce(0, +))
        }
        return max(metrics.totalThickness, longest + 2 * metrics.endPadding)
    }

    /// Icon-only width: the floor every cell is entitled to.
    private func minimumLength(for item: DockItem) -> CGFloat {
        if item.isSeparator { return metrics.separatorLength }
        // The clock is text, and text that has been truncated tells you the wrong time. Its floor
        // is what it actually needs, so it is never the cell that gives way.
        if item.isClock { return clockLength() }
        return metrics.iconSize + metrics.itemSpacing
    }

    /// The room the clock needs, measured rather than guessed.
    ///
    /// Measured with monospaced digits, which is also what draws it: a proportional 1 is narrower
    /// than a 0, so a clock sized to "11:11" reflows the whole bar when it reaches "10:00".
    private func clockLength() -> CGFloat {
        guard settings.clockStyle == .digital else {
            return metrics.iconSize + metrics.itemSpacing
        }
        let lines = ClockContent.lines(
            at: Date(), format: settings.clockFormat, isVertical: settings.edge.isVertical)
        guard settings.edge.isVertical == false else {
            return metrics.iconSize + metrics.itemSpacing
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: metrics.labelFontSize, weight: .medium)
        let widest = lines.reduce(CGFloat.zero) { widest, line in
            max(widest, ceil((line as NSString).size(withAttributes: [.font: font]).width))
        }
        return widest + metrics.horizontalPadding * 2 + metrics.itemSpacing
    }

    /// Only running apps become buttons — they are the "tasks" in a taskbar. A pinned app that is
    /// not running stays a plain icon, as it does on Windows.
    ///
    /// Full-width bars give every button the same width, which is what makes a row of them read as
    /// a taskbar rather than a ragged list; long names are then truncated with an ellipsis. A bar
    /// that hugs its icons sizes each button to its text instead, so a short list stays compact,
    /// treating the same number as a ceiling.
    private func desiredLength(for item: DockItem) -> CGFloat {
        let minimum = minimumLength(for: item)
        guard settings.drawsLabels, item.isTask, item.isRunning else { return minimum }
        guard settings.spanMode != .fullSpan else { return max(minimum, metrics.buttonWidth) }

        let text = item.displayName
        let textWidth: CGFloat
        if let cached = labelWidthCache[text] {
            textWidth = cached
        } else {
            let measured = ceil((text as NSString).size(withAttributes: [.font: metrics.labelFont]).width)
            if labelWidthCache.count >= 512 { labelWidthCache.removeAll(keepingCapacity: true) }
            labelWidthCache[text] = measured
            textWidth = measured
        }
        let wanted = metrics.horizontalPadding * 2 + metrics.iconSize + metrics.labelGap + textWidth
        return max(minimum, min(metrics.buttonWidth, wanted))
    }

    /// A cell narrowed to nearly its floor has no room for text; below this it reverts to an icon.
    private func hasRoomForLabel(_ item: DockItem, length: CGFloat) -> Bool {
        guard settings.drawsLabels, item.isTask, item.isRunning else { return false }
        return length >= minimumLength(for: item) + 30 * settings.barSize.multiplier
    }

    private func recomputeGeometry(available: CGFloat) {
        let minimums = items.map(minimumLength)
        let desired = items.map(desiredLength)
        let room = max(0, available - 2 * metrics.endPadding)
        rowRanges = BarLayoutSolver.rows(minimums: minimums, desired: desired, rows: metrics.rows)

        cellLengths = Array(repeating: 0, count: items.count)
        cellOrigins = Array(repeating: 0, count: items.count)
        cellRows = Array(repeating: 0, count: items.count)

        // Each row is solved on its own, against the whole length of the bar: a row is a bar's worth
        // of cells, and the row above it neither lends nor borrows width.
        for (row, range) in rowRanges.enumerated() {
            let lengths = BarLayoutSolver.lengths(
                minimums: Array(minimums[range]), desired: Array(desired[range]), available: room)

            let anchored = anchoredCount(in: range)
            let leadingCount = range.count - anchored
            let anchoredLength = lengths.suffix(anchored).reduce(0, +)
            let leadingLength = lengths.prefix(leadingCount).reduce(0, +)

            // The leading group gets everything except the strip the trailing group occupies, so a
            // trailing alignment or an over-long run cannot run into the Trash.
            var offset = contentStart(
                contentLength: leadingLength, available: available - anchoredLength)
            for position in 0..<leadingCount {
                place(range.lowerBound + position, in: row, at: offset, length: lengths[position])
                offset += lengths[position]
            }

            offset = available - metrics.endPadding - anchoredLength
            for position in leadingCount..<range.count {
                place(range.lowerBound + position, in: row, at: offset, length: lengths[position])
                offset += lengths[position]
            }
        }
    }

    private func place(_ index: Int, in row: Int, at offset: CGFloat, length: CGFloat) {
        cellLengths[index] = length
        cellOrigins[index] = offset
        cellRows[index] = row
    }

    /// Where one row sits across the bar, and how thick it is.
    ///
    /// Rows stack in reading order: downwards on a horizontal bar, rightwards on a vertical one. The
    /// band is measured off the view's own bounds rather than off `metrics.thickness`, so the rows
    /// still add up exactly after the window frame has been rounded to whole points.
    private func rowBand(_ row: Int) -> (origin: CGFloat, thickness: CGFloat) {
        let across = settings.edge.isVertical ? bounds.width : bounds.height
        let thickness = across / CGFloat(max(1, metrics.rows))
        return settings.edge.isVertical
            ? (CGFloat(row) * thickness, thickness)
            : (bounds.height - CGFloat(row + 1) * thickness, thickness)
    }

    /// Where the first cell starts. In `.fullSpan` the bar is far longer than its contents, so the
    /// icons need an anchor; when it hugs its contents every alignment collapses to the same result.
    private func contentStart(contentLength: CGFloat, available: CGFloat) -> CGFloat {
        switch settings.itemAlignment {
        case .leading: metrics.endPadding
        case .center: max(metrics.endPadding, (available - contentLength) / 2)
        case .trailing: max(metrics.endPadding, available - contentLength - metrics.endPadding)
        }
    }

    /// Cells at the end of this row anchored to the far end of the bar rather than following the
    /// others.
    ///
    /// Only in full-width mode, where there is a gap to push into. A bar that hugs its icons has
    /// nothing to spread across.
    ///
    /// The disks, the Trash and the clock all belong at that end, and any of them can be absent — so
    /// this counts the *run* of them rather than testing whether one particular cell is last.
    /// Testing for the Trash alone was what made adding a clock after it un-anchor both: the last
    /// cell was no longer the Trash, so nothing was held at the end and the whole strip closed up
    /// beside the apps.
    ///
    /// Counted per row because that run is at the very end of the strip, so only the row it fell
    /// into has any of it.
    private func anchoredCount(in range: Range<Int>) -> Int {
        guard settings.spanMode == .fullSpan else { return 0 }
        var count = 0
        for index in range.reversed() {
            guard items[index].isTrash || items[index].isClock || items[index].isVolume
                    || items[index].isOverflow else { break }
            count += 1
        }
        return count
    }

    private func maskedCorners(for edge: BarEdge) -> CACornerMask {
        switch edge {
        case .bottom: [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        case .left: [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case .right: [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        }
    }

    // MARK: - Item views

    private func rebuildItemViews(clockNeedsRefresh: Bool = true, forceIcons: Bool = false) {
        // Read before the pool is reshuffled: which cell the keyboard was on, and where it stood.
        let focused = keyboardFocus.flatMap { index in
            itemViews.indices.contains(index) ? (id: itemViews[index].item.id, index: index) : nil
        }

        // Pooled per id rather than keyed by it. Two cells can share an id, and a table holding one
        // view per id silently dropped the other: never reused and never removed, it stayed on the
        // bar for good, frozen as it last drew — through every later rebuild, relayout and change of
        // style. Every view now either goes back into the strip or out of the hierarchy.
        var reusable: [String: [ItemView]] = [:]
        for view in itemViews { reusable[view.item.id, default: []].append(view) }

        var hierarchyChanged = false
        var next: [ItemView] = []
        next.reserveCapacity(items.count)
        let usesIndicatorLane = !settings.drawsLabels
        for item in items {
            let view: ItemView
            let shouldRefreshIcon: Bool
            if let existing = reusable[item.id]?.first {
                reusable[item.id]?.removeFirst()
                let iconIdentityChanged = existing.item.kind != item.kind
                    || existing.item.overflowPreviewURLs != item.overflowPreviewURLs
                existing.item = item
                existing.edge = settings.edge
                existing.metrics = metrics
                view = existing
                shouldRefreshIcon = forceIcons || iconIdentityChanged || existing.icon == nil || existing === dropTargetView
            } else {
                view = ItemView(item: item, edge: settings.edge, metrics: metrics)
                view.delegate = self
                addSubview(view)
                hierarchyChanged = true
                shouldRefreshIcon = true
            }
            view.usesIndicatorLane = usesIndicatorLane
            view.toolboxIndicator = item.isAppsMenu ? toolboxIndicator : .idle
            if shouldRefreshIcon {
                view.icon = shownIcon(on: view)
            }
            if item.isClock {
                view.clockStyle = settings.clockStyle
                if view.clockLines.isEmpty || hierarchyChanged || clockNeedsRefresh {
                    view.clockLines = ClockContent.lines(
                        at: Date(), format: settings.clockFormat, isVertical: settings.edge.isVertical)
                }
            }
            next.append(view)
        }
        for orphan in reusable.values.joined() {
            orphan.removeFromSuperview()
            hierarchyChanged = true
        }
        itemViews = next
        // The bar can change while the modifiers are held — an app launching is enough — and the
        // annotations have to follow the cells rather than the other way round.
        applyOverlay()
        applyProgress()

        // Only adjust z-order when subviews were actually added or removed; avoids per-refresh
        // superview churn across every display.
        if hierarchyChanged {
            pinTray.removeFromSuperview()
            addSubview(pinTray, positioned: .above, relativeTo: effectView)
            caret.removeFromSuperview()
            addSubview(caret)
        }

        if let focused { followKeyboardFocus(from: focused) }
    }

    /// Keeps the keyboard on its cell through a rebuild, which happens whenever anything on the bar
    /// changes — an app launching, a badge, a window opening.
    ///
    /// The same cell if it is still there, found by id since it may have moved; otherwise whatever
    /// now stands where it stood, which is what quitting an app from the keyboard should leave you
    /// on. Only a move is announced. The bar rebuilds every few seconds while anything is changing,
    /// and VoiceOver repeating the cell you are already on each time would be unusable.
    private func followKeyboardFocus(from previous: (id: String, index: Int)) {
        let same = items.firstIndex { $0.id == previous.id }
        guard let index = same ?? BarNavigation.stop(near: previous.index, in: items) else {
            // Nothing left on the bar to be on.
            keyboardFocus = nil
            onLeaveKeyboard?()
            return
        }
        setKeyboardFocus(index, announce: same == nil)
    }

    /// Re-reads every cell's icon, for when the icons themselves changed rather than the items.
    func reloadIcons() {
        for view in itemViews { view.icon = shownIcon(on: view) }
    }

    /// The cell's own icon — except on the Trash while a disk is held over it, which stays Eject
    /// through the rebuilds that go on happening under a drag.
    func shownIcon(on view: ItemView) -> NSImage? {
        guard view === dropTargetView, dropTargetEjects else { return icon(for: view.item) }
        return IconService.shared.ejectIcon(pointSize: metrics.iconSize, scale: scale)
    }

    private func applyProgress() {
        for view in itemViews {
            view.progress = view.item.progressKey.flatMap { progress[$0] }
        }
    }

    private func applyOverlay() {
        for view in itemViews {
            view.slotNumber = overlay == .slotNumbers ? view.item.slotNumber : nil
            view.activity = overlay == .activity ? view.item.pid.flatMap { activity[$0] } : nil
        }
    }

    /// The bar's own ground: a vibrancy material, or the flat colour the user picked.
    ///
    /// The two are exclusive. A colour drawn *over* a material is neither one nor the other — pick
    /// 80% black and you would get 80% black over a blur of the desktop, which is darker than
    /// asked for and moves when the wallpaper does.
    private func applyBackground() {
        effectView.isHidden = !settings.material.usesVibrancy
        effectView.material = settings.material.nsMaterial
        layer?.backgroundColor = settings.material.usesVibrancy
            ? NSColor.clear.cgColor
            : settings.tint.color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            separatorLine.layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.13)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
        }
    }

    func icon(for item: DockItem) -> NSImage? {
        switch item.kind {
        case .trash(let isEmpty):
            IconService.shared.trashIcon(isEmpty: isEmpty, pointSize: metrics.iconSize, scale: scale)
        case .appsMenu:
            IconService.shared.appsMenuIcon(
                pointSize: metrics.iconSize, scale: scale, appearance: effectiveAppearance)
        case .overflow:
            IconService.shared.overflowIcon(
                urls: item.overflowPreviewURLs,
                pointSize: metrics.iconSize,
                scale: scale,
                appearance: effectiveAppearance)
        case .separator:
            nil
        default:
            item.url.map {
                IconService.shared.icon(
                    for: $0, key: item.iconOverrideKey, pointSize: metrics.iconSize, scale: scale)
            }
        }
    }

    /// The launcher glyph is tinted to the current appearance, so it has to be redrawn when that
    /// changes — app icons do not care, but this one does.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
        rebuildItemViews(clockNeedsRefresh: false, forceIcons: true)
        syncPulse()
        needsLayout = true
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        effectView.frame = bounds
        layoutSeparatorLine()
        recomputeGeometry(available: settings.edge.isVertical ? bounds.height : bounds.width)

        for (index, view) in itemViews.enumerated() {
            let length = cellLengths.indices.contains(index) ? cellLengths[index] : metrics.iconSize
            let offset = cellOrigins.indices.contains(index) ? cellOrigins[index] : 0
            let band = rowBand(cellRows.indices.contains(index) ? cellRows[index] : 0)
            view.showsLabel = hasRoomForLabel(items[index], length: length)
            // On a vertical bar the axis runs downward from the top, so a larger offset is lower —
            // which is what puts the trailing group at the bottom.
            view.frame = settings.edge.isVertical
                ? NSRect(x: band.origin, y: bounds.height - offset - length,
                         width: band.thickness, height: length)
                : NSRect(x: offset, y: band.origin, width: length, height: band.thickness)
        }
        layoutPinTray()
        layoutCaret()
    }

    /// Spans every cell of the pin group, including any separators the user put between them.
    ///
    /// One slab per row: a pin group long enough to wrap would otherwise be given a single union
    /// rectangle covering both rows end to end, including everything that is not a pin between them.
    private func layoutPinTray() {
        let pins = itemViews.indices.filter { items.indices.contains($0) && items[$0].isPinLauncher }
        let slabs: [NSRect] = rowRanges.compactMap { range in
            let inRow = pins.filter(range.contains)
            guard let first = inRow.first, let last = inRow.last else { return nil }
            let union = (first...last).reduce(itemViews[first].frame) { $0.union(itemViews[$1].frame) }
            return (settings.edge.isVertical
                ? union.insetBy(dx: metrics.crossInset, dy: metrics.backgroundInset)
                : union.insetBy(dx: metrics.backgroundInset, dy: metrics.crossInset)).integral
        }
        pinTray.isHidden = slabs.isEmpty
        pinTray.frame = bounds
        pinTray.cornerRadius = max(4, metrics.iconSize * 0.2)
        pinTray.slabs = slabs
    }

    // MARK: - Attention pulse

    /// A slow glow under the cells that are asking to be looked at.
    ///
    /// Timed rather than animated because the cells draw themselves: a `CABasicAnimation` would have
    /// nothing to animate. It runs only while something actually needs attention, and only the cells
    /// that do are redrawn.
    private func syncPulse() {
        let wanted = items.contains(where: \.needsAttention)
        if wanted, pulseTimer == nil {
            pulseStart = Date()
            // An app can ask for attention all night, so this too stops while the displays sleep.
            // Not stretched in Low Power Mode: it is an animation.
            pulseTimer = Poll(every: 0.1, tolerance: 0.03, stretchesInLowPowerMode: false) {
                [weak self] in self?.pulse()
            }
        } else if !wanted, pulseTimer != nil {
            stopPulse()
        }
    }

    private func pulse() {
        let period = 1.6
        let phase = (sin(Date().timeIntervalSince(pulseStart) * 2 * .pi / period) + 1) / 2
        for view in itemViews where view.item.needsAttention {
            view.attentionPhase = phase
        }
    }

    func hideTooltip() {
        tooltip.hide()
        calendar.hide()
    }

    // MARK: - Clock

    /// Wakes at the top of each minute, and only while there is a clock to update.
    ///
    /// Scheduled to the boundary rather than on a 60-second repeat: a repeating timer started at
    /// :30 would change the reading half a minute after everyone else's clock did.
    private func syncClock() {
        clockTimer?.invalidate()
        clockTimer = nil
        guard settings.showClock, window != nil else { return }

        let fire = ClockContent.nextMinute(after: Date())
        let timer = Timer(fire: fire, interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickClock() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    private func tickClock() {
        let lines = ClockContent.lines(
            at: Date(), format: settings.clockFormat, isVertical: settings.edge.isVertical)
        for view in itemViews where view.item.isClock {
            view.clockLines = lines
            view.needsDisplay = true
        }
        // A dial has no text and never changes width; digits can, when the hour gains a digit.
        if settings.clockStyle == .digital { needsLayout = true }
    }

    func stopPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
        for view in itemViews { view.attentionPhase = 0 }
    }

    func stopClock() {
        clockTimer?.invalidate()
        clockTimer = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopPulse()
            stopClock()
            tooltip.hide()
            calendar.hide()
        } else {
            syncPulse()
            syncClock()
        }
    }

    /// A hairline on the screen-facing side keeps colour icons legible against a bright wallpaper.
    private func layoutSeparatorLine() {
        let hairline = 1.0 / max(scale, 1)
        separatorLine.frame = switch settings.edge {
        case .bottom: NSRect(x: 0, y: bounds.maxY - hairline, width: bounds.width, height: hairline)
        case .left: NSRect(x: bounds.maxX - hairline, y: 0, width: hairline, height: bounds.height)
        case .right: NSRect(x: 0, y: 0, width: hairline, height: bounds.height)
        }
    }

    func layoutCaret() {
        guard let index = caretIndex else {
            caret.isHidden = true
            return
        }
        caret.isHidden = false
        let position = caretPosition(for: index)
        // A caret past the last cell belongs to the last row, which is where that drop would land.
        let band = rowBand(cellRows.indices.contains(index) ? cellRows[index] : (cellRows.last ?? 0))
        caret.frame = settings.edge.isVertical
            ? NSRect(x: band.origin + 3, y: position - 1, width: band.thickness - 6, height: 2)
            : NSRect(x: position - 1, y: band.origin + 3, width: 2, height: band.thickness - 6)
    }

    private func caretPosition(for index: Int) -> CGFloat {
        let offset: CGFloat = if cellOrigins.indices.contains(index) {
            cellOrigins[index]
        } else if let last = cellOrigins.indices.last {
            cellOrigins[last] + cellLengths[last]
        } else {
            metrics.endPadding
        }
        return settings.edge.isVertical ? bounds.height - offset : offset
    }

}

/// The slabs behind the pinned launchers.
///
/// Drawn rather than a layer per run: how many runs there are depends on how the pins wrapped, and a
/// pool of views that grows and shrinks with the layout is more machinery than two rounded rects
/// deserve.
private final class PinTrayView: NSView {
    var slabs: [NSRect] = [] { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 4 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        for slab in slabs {
            NSBezierPath(roundedRect: slab, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
    }
}

