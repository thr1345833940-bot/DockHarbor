import AppKit
import Combine
import UniformTypeIdentifiers
import TrashKit
import HarborToolboxKit

/// The launcher popup: a search field, a grouped list of apps, a customizable desktop grid,
/// and the optional toolbox panel.
@MainActor
final class LauncherPanelController: NSObject, ObservableObject {
    private static let width: CGFloat = 740
    private static let rowHeight: CGFloat = 40
    private static let headerHeight: CGFloat = 28
    static let iconSize: CGFloat = 28
    private static let searchHeight: CGFloat = 36
    private static let footerHeight: CGFloat = 44
    private static let horizontalInset: CGFloat = 16
    /// Clear of the bar, in the way the system's own menus stand clear of the menu bar.
    private static let gap: CGFloat = 6
    private static let screenMargin: CGFloat = 8
    /// A click on the launcher button that arrives just after the panel lost key is the *same*
    /// click that dismissed it, and must not reopen what it just closed.
    private static let reopenGuard: TimeInterval = 0.25

    /// Supplied by the model: "favourites" means the apps pinned to the bar.
    var favorites: () -> [URL] = { [] }
    var source: AppsMenuSource = .allApps
    /// Whether All Apps also lists settings panes, folders and the power actions.
    var showsSystemItems = true
    /// The settings action, reachable via the unified `···` menu and `⌘,`.
    var onShowSettings: (() -> Void)?

    let catalog: AppCatalogService
    let recents: RecentAppsService

    let panel = LauncherPanel()
    let searchField = NSSearchField()
    let pinButton = NSButton()
    let viewOptions = NSButton()
    let scrollView = LauncherDesktopScrollView()
    let scrollFade = LauncherScrollFadeView()
    let undoToast = LauncherUndoToastView()
    let tableView = LauncherCatalogTable()
    let grid = LauncherGridView()
    let tabs = LauncherSegmentedControl(labels: [String(localized: "Launcher Desktop"), String(localized: "All Apps")])
    let filterBar = NSStackView()
    let toolboxFilterBar = NSStackView()
    let allAppsCountLabel = NSTextField(labelWithString: "")
    var filterButtons: [(filter: DesktopFilter, button: LauncherFilterPill)] = []
    var toolboxFilterButtons: [(runningOnly: Bool, button: LauncherFilterPill)] = []
    private var toolboxCancellables = Set<AnyCancellable>()
    let layoutStore: LauncherLayoutStore
    enum Page: Int { case desktop, allApps, toolbox }
    var page: Page = .desktop
    var desktopSelected: Bool {
        get { page == .desktop }
        set { page = newValue ? .desktop : .allApps }
    }
    let toolbox: HarborToolboxController?
    private var toolboxView: NSView?
    var showingToolbox: Bool { page == .toolbox && toolbox != nil }
    var isPinned = false
    var gridDensity: LauncherGridDensity = .standard
    var desktopFilter: DesktopFilter = .all
    var displayedDesktopItems: [LauncherItem] = []
    var displayedDesktopCatalog: [CatalogEntry] = []
    var folderID: UUID?
    var savedDesktopScrollOrigin = NSPoint.zero
    var menuDepth = 0
    var modalDepth = 0
    var pendingCatalog = false
    var isLayingOut = false
    var listSource: AppsMenuSource = .allApps
    var rememberedSize = NSSize(width: 740, height: 624)
    var persistedSize = NSSize(width: 740, height: 624)
    @Published var centerPanel = false
    @Published private(set) var extraScanPaths: [String] = []
    let footerContainer = NSView()
    let footerButton = NSButton()
    let footerCountLabel = NSTextField(labelWithString: "")
    let powerBar = NSStackView()
    let powerMenuButton = NSButton()
    let power = PowerService()
    private let topSeparator = LauncherHairlineView()
    private let bottomSeparator = LauncherHairlineView()
    private let borderOverlay = LauncherPanelBorderView(cornerRadius: 22)
    private var footerHeightConstraint: NSLayoutConstraint?
    private var headerInlineConstraints: [NSLayoutConstraint] = []
    private var headerStackedConstraints: [NSLayoutConstraint] = []
    private var headerToolboxInlineConstraints: [NSLayoutConstraint] = []
    private var headerToolboxStackedConstraints: [NSLayoutConstraint] = []
    private var headerCountConstraints: [NSLayoutConstraint] = []
    private var headerHiddenConstraints: [NSLayoutConstraint] = []
    private enum HeaderFilterLayout { case inline, stacked, toolboxInline, toolboxStacked, hidden }
    private var headerFilterLayout = HeaderFilterLayout.inline
    private var headerShowsCount = false
    let emptyLabel = NSTextField(labelWithString: "")

    enum DesktopFilter: Equatable {
        case all
        case favorites
        case recentApps
    }

    enum Row {
        case header(String)
        case app(CatalogEntry)
    }
    var rows: [Row] = []

    var anchor = NSRect.zero
    var barFrame = NSRect.zero
    var edge = BarEdge.bottom
    var anchorScreen: NSScreen?
    var onDismiss: (() -> Void)?
    /// Restored when the launcher closes without launching anything, so a stray Escape does not
    /// leave the user typing into an agent that owns no windows.
    var previousApp: NSRunningApplication?
    var lastClose = Date.distantPast
    var isTearingDown = false

    var isVisible: Bool { panel.isVisible }

    init(catalog: AppCatalogService, recents: RecentAppsService, layoutStore: LauncherLayoutStore = LauncherLayoutStore(),
         toolbox: HarborToolboxController? = nil) {
        self.toolbox = toolbox
        self.layoutStore = layoutStore
        self.catalog = catalog
        self.recents = recents
        if let rawDensity = UserDefaults.standard.string(forKey: "launcherGridDensity"),
           let savedDensity = LauncherGridDensity(rawValue: rawDensity) {
            self.gridDensity = savedDensity
        }
        super.init()
        buildPanel()
        panel.onOpenSettings = { [weak self] in
            self?.showSettings()
            return true
        }
        if let toolbox {
            tabs.segmentCount = 3
            tabs.setLabel(String(localized: "Toolbox"), forSegment: 2)
            toolbox.onPinChanged = { [weak self] pinned in
                guard let self else { return }
                self.isPinned = pinned
                self.panel.level = pinned ? .floating : .popUpMenu
                self.syncPinButton()
            }
            toolbox.$runningOnly
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.syncToolboxFilterButtons() }
                .store(in: &toolboxCancellables)
            panel.onCancel = { [weak self] in
                guard let self, self.showingToolbox else { return false }
                if self.toolbox?.dismissTransientState() == true { return true }
                guard self.toolbox?.isPresentingModal != true else { return false }
                let searchFocused = self.panel.firstResponder === self.searchField
                    || (self.searchField.currentEditor() != nil && self.panel.firstResponder === self.searchField.currentEditor())
                return self.handleToolboxEscape(searchFocused: searchFocused)
            }
        }
        if let saved = UserDefaults.standard.string(forKey: "launcherPanelSize") {
            let size = NSSizeFromString(saved)
            if size.width >= 320 && size.height >= 280 {
                rememberedSize = size
                persistedSize = size
            }
        }
        centerPanel = UserDefaults.standard.bool(forKey: "launcherPanelCentered")
        catalog.onChange = { [weak self] in
            guard let self else { return }
            if self.grid.isDragging || self.menuDepth > 0 || self.modalDepth > 0 {
                self.pendingCatalog = true
                return
            }
            self.reconcileLayout()
            if self.panel.isVisible && !self.showingToolbox { self.reload() }
        }
        extraScanPaths = layoutStore.layout.extraScanPaths
        catalog.configure(extraPaths: extraScanPaths)
    }

    // MARK: - Presentation

    /// - Parameters:
    ///   - anchor: the launcher button, in screen coordinates.
    ///   - handedOver: who to give the keyboard back to when DockHarbor is already in front — because
    ///     the bar had it, and is passing on the app *it* took it from.
    /// - Returns: `true` if the panel opened, `false` if this click closed an open one.
    @discardableResult
    func toggle(
        anchor: NSRect,
        edge: BarEdge,
        screen: NSScreen?,
        barFrame: NSRect? = nil,
        returningTo handedOver: NSRunningApplication? = nil,
        onDismiss: @escaping () -> Void
    ) -> Bool {
        guard !panel.isVisible, Date().timeIntervalSince(lastClose) > Self.reopenGuard else {
            close()
            return false
        }

        self.anchor = anchor
        self.barFrame = barFrame ?? anchor
        self.edge = edge
        self.anchorScreen = screen
        self.onDismiss = onDismiss

        let initialFilter: DesktopFilter = switch source {
        case .allApps: .all
        case .favorites: .favorites
        case .recentApps: .recentApps
        }
        let needsScrollReset = !desktopSelected || desktopFilter != initialFilter || folderID != nil || !searchField.stringValue.isEmpty
        searchField.stringValue = ""
        desktopSelected = true
        desktopFilter = initialFilter
        folderID = nil
        savedDesktopScrollOrigin = .zero
        listSource = source
        tabs.selectedSegment = 0
        // Directory changes arrive via FSEvents (`AppDirectoryMonitor`); use the default staleness
        // window here instead of forcing a full disk rescan on every panel open.
        catalog.refreshIfStale()
        reconcileLayout()
        reload()
        if needsScrollReset { scrollToTop() }

        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front == .current ? handedOver : front
        // An agent is never the active app, and an inactive app's window does not receive typing —
        // so a launcher with a search field has to activate, exactly as Spotlight does.
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        toolbox?.setPanelVisible(showingToolbox)
        return true
    }

    @discardableResult
    func handleToolboxEscape(searchFocused: Bool) -> Bool {
        guard showingToolbox else { return false }
        if toolbox?.dismissTransientState() == true { return true }
        guard toolbox?.isPresentingModal != true else { return false }
        if !searchFocused {
            panel.makeFirstResponder(searchField)
        } else if !searchField.stringValue.isEmpty {
            searchField.stringValue = ""
            toolbox?.query = ""
        } else if !isPinned && toolbox?.isPinned != true {
            close()
        }
        return true
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        panel.level = pinned ? .floating : .popUpMenu
        syncPinButton()
        if showingToolbox {
            toolbox?.setPinned(pinned)
        }
    }

    @objc private func togglePin() {
        setPinned(!isPinned)
    }

    func syncPinButton() {
        let symbol = isPinned ? "pin.fill" : "pin"
        pinButton.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: String(localized: "Keep panel open"))?
            .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
        pinButton.contentTintColor = isPinned ? .systemBlue : NSColor.labelColor.withAlphaComponent(0.65)
        pinButton.layer?.backgroundColor = isPinned
            ? NSColor.systemBlue.withAlphaComponent(0.16).cgColor
            : NSColor.clear.cgColor
        pinButton.toolTip = isPinned
            ? String(localized: "Unpin panel")
            : String(localized: "Keep panel open")
    }

    func close(didLaunch: Bool = false) {
        guard panel.isVisible else { return }
        persistPanelSizeIfNeeded()
        isTearingDown = true
        undoToast.dismiss()
        toolbox?.setPanelVisible(false)
        isPinned = false
        panel.level = .popUpMenu
        syncPinButton()
        grid.cancelDrag()
        grid.clearHoveredTile()
        panel.orderOut(nil)
        isTearingDown = false
        lastClose = Date()

        // Whatever the user was in before stays in front — but only if nobody else has taken the
        // front already. Dismissing by clicking straight into another app must not snatch that app's
        // focus back out from under the click that chose it.
        if !didLaunch, NSWorkspace.shared.frontmostApplication == .current,
           let previousApp, previousApp != .current {
            previousApp.activate()
        }
        previousApp = nil

        let dismiss = onDismiss
        onDismiss = nil
        dismiss?()
    }

    /// Closes for the bar, which is taking the keyboard over, and says who the keyboard would have
    /// gone back to — the bar gives it back there itself, later. Handing it back now as well would
    /// send it to that app and straight out again.
    func relinquishKeyboard() -> NSRunningApplication? {
        let returnApp = previousApp
        close(didLaunch: true)
        return returnApp
    }

    func removeUninstalledApp(at url: URL) {
        let targetPath = url.standardizedFileURL.path
        let matches = layoutStore.layout.applications.filter { $0.path == targetPath }
        guard !matches.isEmpty else { return }
        editLayout { layout in
            for match in matches {
                layout.removeApp(match.id)
            }
        }
    }

    // MARK: - Content

    /// System rows are appended to All Apps rather than given a list of their own, so one search
    /// reaches an application, a settings pane, a folder and Restart alike. They carry system
    /// categories, which sort after every application category — so browsing still opens on apps.
    private func entries() -> [CatalogEntry] {
        switch searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? listSource : .allApps {
        case .allApps:
            guard showsSystemItems else { return catalog.entries }
            var all = catalog.entries + SystemCatalog.settingsPanes() + SystemCatalog.folders()
            // The power actions live in the footer bar, so a permanent list section would duplicate
            // them. They still answer to search queries like "restart".
            if !searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
                all += SystemCatalog.power()
            }
            return all
        case .recentApps:
            return recents.entries()
        case .favorites:
            return favorites().map { url in
                let name = FileManager.default.displayName(atPath: url.path)
                return CatalogEntry(url: url, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
            }
        }
    }

    var showingDesktop: Bool {
        desktopSelected && searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func computeDesktopDisplay() -> (items: [LauncherItem], catalog: [CatalogEntry]) {
        let layout = layoutStore.layout
        switch desktopFilter {
        case .all:
            return (layout.items, catalog.entries)
        case .favorites:
            let favURLs = favorites()
            let items = layout.filteredApplications(matchingURLs: favURLs, catalog: catalog.entries)
            var mergedCatalog = catalog.entries
            let knownPaths = Set(mergedCatalog.compactMap { $0.url?.standardizedFileURL.path })
            for url in favURLs {
                let path = url.standardizedFileURL.path
                if !knownPaths.contains(path) {
                    let raw = FileManager.default.displayName(atPath: path)
                    let name = raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
                    mergedCatalog.append(CatalogEntry(url: url, name: name))
                }
            }
            return (items, mergedCatalog)
        case .recentApps:
            let recentEntries = recents.entries()
            let urls = recentEntries.compactMap(\.url)
            let items = layout.filteredApplications(matchingURLs: urls, catalog: catalog.entries + recentEntries)
            var mergedCatalog = catalog.entries
            let knownPaths = Set(mergedCatalog.compactMap { $0.url?.standardizedFileURL.path })
            for entry in recentEntries {
                if let path = entry.url?.standardizedFileURL.path, !knownPaths.contains(path) {
                    mergedCatalog.append(entry)
                }
            }
            return (items, mergedCatalog)
        }
    }

    func reload() {
        guard !grid.isDragging else { pendingCatalog = true; return }
        let searchActive = !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        tabs.selectedSegment = page.rawValue
        toolboxView?.isHidden = !showingToolbox

        // Preserve global pin across tab switches while keeping toolbox's internal visibility synced.
        let preservedPin = isPinned
        toolbox?.setPanelVisible(showingToolbox && panel.isVisible)
        if showingToolbox && panel.isVisible && preservedPin {
            toolbox?.setPinned(true)
        } else if !showingToolbox && panel.isVisible && preservedPin != isPinned {
            isPinned = preservedPin
            panel.level = preservedPin ? .floating : .popUpMenu
            syncPinButton()
        }

        viewOptions.isHidden = false
        if showingToolbox {
            toolbox?.query = searchField.stringValue
            searchField.placeholderString = String(localized: "Search Toolbox")
            filterBar.isHidden = true
            toolboxFilterBar.isHidden = false
            syncToolboxFilterButtons()
            allAppsCountLabel.isHidden = true
            powerBar.isHidden = true
            footerContainer.isHidden = true
            bottomSeparator.isHidden = true
            footerHeightConstraint?.constant = 0
            scrollView.isHidden = true
            scrollFade.isHidden = true
            emptyLabel.isHidden = true
            layoutPanel()
            return
        }

        toolboxFilterBar.isHidden = true
        footerContainer.isHidden = false
        bottomSeparator.isHidden = false
        footerHeightConstraint?.constant = Self.footerHeight
        powerBar.isHidden = !showsSystemItems
        scrollFade.isHidden = false

        let filterSource: AppsMenuSource = switch desktopFilter {
        case .all: .allApps
        case .favorites: .favorites
        case .recentApps: .recentApps
        }
        let placeholderSource = desktopSelected ? filterSource : listSource
        searchField.placeholderString = String(localized: "Search \(placeholderSource.title)")

        let layout = layoutStore.layout
        let showFilterBar = showingDesktop
        filterBar.isHidden = !showFilterBar
        allAppsCountLabel.isHidden = showFilterBar
        syncFilterButtons()
        if desktopFilter != .all { folderID = nil }
        if let id = folderID, case .folder? = layout.items.first(where: { $0.id == id }) {
            // Keep folderID valid.
        } else { folderID = nil }
        scrollView.locksScrolling = showingDesktop && folderID != nil
        let documentChanged = scrollView.documentView !== (showingDesktop ? grid as NSView : tableView as NSView)
        if documentChanged {
            if showingDesktop {
                // Tear down table rows before swapping documentView so NSTableView cannot leave
                // any stale header/group views attached to scrollView's clip view.
                rows = []
                tableView.reloadData()
            }
            scrollView.documentView = nil
            scrollView.contentView.setBoundsOrigin(.zero)
            scrollView.documentView = showingDesktop ? grid : tableView
        }
        if showingDesktop {
            let display = computeDesktopDisplay()
            displayedDesktopItems = display.items
            displayedDesktopCatalog = display.catalog
            footerCountLabel.stringValue = "· \(displayedDesktopItems.count)"
            switch desktopFilter {
            case .all:
                emptyLabel.stringValue = String(localized: "Add apps from All Apps or use the desktop menu.")
            case .favorites:
                emptyLabel.stringValue = String(
                    localized: "Pin an app to the bar to see it here",
                    comment: "Shown when the Favourites list is empty")
            case .recentApps:
                emptyLabel.stringValue = String(
                    localized: "No recent apps yet", comment: "Shown when nothing has been launched yet")
            }
            emptyLabel.isHidden = !displayedDesktopItems.isEmpty || folderID != nil
        } else {
            let entries = entries()
            let sections = LauncherContent.sections(
                source: searchActive ? .allApps : listSource, entries: entries, query: searchField.stringValue)
            rows = sections.flatMap { section in
                (section.title.map { [Row.header($0)] } ?? []) + section.entries.map(Row.app)
            }
            let appCount = rows.reduce(0) { count, row in
                if case .app = row { return count + 1 }
                return count
            }
            allAppsCountLabel.stringValue = "\(appCount)"
            footerCountLabel.stringValue = "· \(appCount)"
            emptyLabel.stringValue = emptyMessage
            emptyLabel.isHidden = !rows.isEmpty
            tableView.reloadData()
            selectFirstApp()
        }
        scrollView.isHidden = false
        layoutPanel()
        refreshGrid()
        if documentChanged {
            scrollToTop()
            scrollView.needsDisplay = true
        }
    }

    func scrollToTop() {
        scrollTo(.zero)
    }

    func scrollTo(_ origin: NSPoint) {
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        scrollView.contentView.needsDisplay = true
    }

    func refreshIcons() {
        if grid.isDragging || menuDepth > 0 || modalDepth > 0 { pendingCatalog = true; return }
        if panel.isVisible { reload() }
    }

    func refreshGrid() {
        guard showingDesktop, !grid.isDragging else { return }
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = scrollView.contentSize
        let visibleY = folderID != nil ? savedDesktopScrollOrigin.y : 0
        let showingAllDesktop = desktopFilter == .all
        grid.allowsReordering = showingAllDesktop
        grid.configure(
            items: displayedDesktopItems,
            catalog: displayedDesktopCatalog,
            folderID: showingAllDesktop ? folderID : nil,
            width: max(1, size.width),
            height: size.height,
            visibleOriginY: visibleY,
            positions: showingAllDesktop ? layoutStore.layout.positions : [:],
            savedColumns: showingAllDesktop ? layoutStore.layout.gridColumns : nil,
            density: gridDensity)
    }

    func persistPanelSizeIfNeeded() {
        guard rememberedSize != persistedSize else { return }
        persistedSize = rememberedSize
        UserDefaults.standard.set(NSStringFromSize(rememberedSize), forKey: "launcherPanelSize")
    }

    func reconcileLayout() {
        var next = layoutStore.layout
        next.includeInstalledApps(catalog.entries)
        if next != layoutStore.layout { saveLayout(next, reload: false) }
    }

    func saveLayout(_ layout: LauncherLayout, reload shouldReload: Bool = true, parent: NSWindow? = nil, backingUpCurrent: Bool = false) {
        let changed = layout != layoutStore.layout
        do { try layoutStore.save(layout, backingUpCurrent: backingUpCurrent) }
        catch {
            NSLog("DockHarbor: launcher layout could not be saved: \(error)")
            if shouldReload && panel.isVisible { reload() }
            showMessage(String(localized: "Could not save desktop layout"), detail: error.localizedDescription, parent: parent)
            return
        }
        if changed { undoToast.dismiss() }
        if extraScanPaths != layout.extraScanPaths { extraScanPaths = layout.extraScanPaths }
        catalog.configure(extraPaths: layout.extraScanPaths)
        if shouldReload && panel.isVisible { reload() }
    }

    func editLayout(parent: NSWindow? = nil, _ edit: (inout LauncherLayout) -> Void) {
        var next = layoutStore.layout
        edit(&next)
        saveLayout(next, parent: parent)
    }

    var emptyMessage: String {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            return String(
                localized: "No apps match “\(query)”",
                comment: "Shown in place of the list when a search finds nothing")
        }
        return switch listSource {
        case .allApps: String(
            localized: "Still looking…", comment: "Shown while the applications folders are being scanned")
        case .recentApps: String(
            localized: "No recent apps yet", comment: "Shown when nothing has been launched yet")
        case .favorites: String(
            localized: "Pin an app to the bar to see it here",
            comment: "Shown when the Favourites list is empty")
        }
    }

    /// A file's own icon where there is a file, and a symbol where there is not.
    func icon(for entry: CatalogEntry) -> NSImage {
        if let url = entry.url {
            return IconService.shared.icon(for: url, key: entry.bundleID.map { "app:\($0)" },
                                           pointSize: Self.iconSize, scale: panel.backingScaleFactor)
        }
        let name = entry.symbolName ?? "questionmark"
        let configuration = NSImage.SymbolConfiguration(pointSize: Self.iconSize * 0.72, weight: .regular)
        return NSImage(systemSymbolName: name, accessibilityDescription: entry.name)?
            .withSymbolConfiguration(configuration) ?? NSImage()
    }

    // MARK: - Selection

    private func appRow(from index: Int, step: Int) -> Int? {
        var candidate = index
        while candidate >= 0 && candidate < rows.count {
            if case .app = rows[candidate] { return candidate }
            candidate += step
        }
        return nil
    }

    private func selectFirstApp() {
        guard let row = appRow(from: 0, step: 1) else { return }
        select(row)
    }

    private func select(_ row: Int) {
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    func moveSelection(by step: Int) {
        guard !showingDesktop, !showingToolbox else { return }
        let current = tableView.selectedRow
        let start = current < 0 ? (step > 0 ? 0 : rows.count - 1) : current + step
        if let row = appRow(from: start, step: step) { select(row) }
    }

    func activateSelection() {
        guard !showingDesktop, !showingToolbox, rows.indices.contains(tableView.selectedRow),
              case .app(let entry) = rows[tableView.selectedRow] else { return }
        perform(entry)
    }

    func perform(_ entry: CatalogEntry) {
        switch entry.action {
        case .launch(let url):
            guard FileManager.default.fileExists(atPath: url.path) else {
                showMessage(String(localized: "Application unavailable"), detail: entry.name)
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .power(let action):
            close(didLaunch: true)
            power.perform(action)
            return
        }
        close(didLaunch: true)
    }

    @objc private func rowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < rows.count, case .app(let entry) = rows[row] else { return }
        perform(entry)
    }

    @objc private func openApplicationsFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
        close(didLaunch: true)
    }

    @objc func showSettings() {
        close(didLaunch: true)
        onShowSettings?()
    }

    // MARK: - Geometry

    func height(for row: Row) -> CGFloat {
        switch row {
        case .header: Self.headerHeight
        case .app: Self.rowHeight
        }
    }

    func layoutPanel() {
        guard !isLayingOut else { return }
        isLayingOut = true
        defer { isLayingOut = false }
        let visible = (anchorScreen ?? panel.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let safe = LauncherPanelGeometry.safeArea(visible: visible, bar: barFrame, edge: edge,
                                                  margin: Self.screenMargin, gap: Self.gap)
        let frame = LauncherPanelGeometry.frame(safe: safe, anchor: anchor, edge: edge,
                                               preferred: rememberedSize, centered: centerPanel)
        panel.minSize = NSSize(width: min(340, safe.width), height: min(300, safe.height))
        panel.maxSize = safe.size
        updateHeaderLayout(width: frame.width)
        if panel.frame != frame { panel.setFrame(frame, display: panel.isVisible) }
    }

    private func updateHeaderLayout(width: CGFloat) {
        let next: HeaderFilterLayout
        let available = width - Self.horizontalInset * 2 - tabs.preferredWidth - 12
        if showingToolbox {
            let filterWidth = toolboxFilterButtons.reduce(CGFloat.zero) { $0 + $1.button.intrinsicContentSize.width }
                + toolboxFilterBar.spacing * CGFloat(max(0, toolboxFilterButtons.count - 1))
            next = available < filterWidth ? .toolboxStacked : .toolboxInline
        } else if showingDesktop {
            let filterWidth = filterButtons.reduce(CGFloat.zero) { $0 + $1.button.intrinsicContentSize.width }
                + filterBar.spacing * CGFloat(max(0, filterButtons.count - 1))
            next = available < filterWidth ? .stacked : .inline
        } else { next = .hidden }
        func constraints(for layout: HeaderFilterLayout) -> [NSLayoutConstraint] {
            switch layout {
            case .inline: headerInlineConstraints
            case .stacked: headerStackedConstraints
            case .toolboxInline: headerToolboxInlineConstraints
            case .toolboxStacked: headerToolboxStackedConstraints
            case .hidden: headerHiddenConstraints
            }
        }
        if next != headerFilterLayout {
            NSLayoutConstraint.deactivate(constraints(for: headerFilterLayout))
            headerFilterLayout = next
            NSLayoutConstraint.activate(constraints(for: next))
        }
        let showCount = !showingDesktop && !showingToolbox
        if showCount != headerShowsCount {
            headerShowsCount = showCount
            if showCount { NSLayoutConstraint.activate(headerCountConstraints) }
            else { NSLayoutConstraint.deactivate(headerCountConstraints) }
        }
    }

    // MARK: - Construction

    private func buildPanel() {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 22
        effect.layer?.masksToBounds = true
        panel.contentView = effect
        panel.delegate = self
        panel.minSize = NSSize(width: 340, height: 300)

        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.selectedSegment = 0

        pinButton.imagePosition = .imageOnly
        pinButton.isBordered = false
        pinButton.wantsLayer = true
        pinButton.layer?.cornerRadius = 8
        pinButton.refusesFirstResponder = true
        pinButton.target = self
        pinButton.action = #selector(togglePin)
        syncPinButton()

        viewOptions.image = NSImage(
            systemSymbolName: "ellipsis",
            accessibilityDescription: String(localized: "Options"))?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        viewOptions.imagePosition = .imageOnly
        viewOptions.isBordered = false
        viewOptions.wantsLayer = true
        viewOptions.layer?.cornerRadius = 8
        viewOptions.contentTintColor = NSColor.labelColor.withAlphaComponent(0.65)
        viewOptions.refusesFirstResponder = true
        viewOptions.target = self
        viewOptions.action = #selector(showOptions)
        viewOptions.toolTip = String(localized: "Options")

        buildFilterBar()
        buildToolboxFilterBar()
        allAppsCountLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        allAppsCountLabel.textColor = NSColor.labelColor.withAlphaComponent(0.42)
        allAppsCountLabel.alignment = .right

        grid.onOpen = { [weak self] app in self?.openDesktopApp(app) }
        grid.onOpenFolder = { [weak self] folder in self?.openFolder(folder.id) }
        grid.onCloseFolder = { [weak self] in self?.backToDesktop() }
        grid.onRenameFolder = { [weak self] folder in self?.renameFolder(folder) }
        grid.onMenu = { [weak self] id, view, event in
            self?.showGridMenu(id: id, view: view, event: event)
        }
        grid.onDrop = { [weak self] id, drop in self?.dropItem(id, drop: drop) }
        grid.onDragging = { [weak self] dragging in
            guard let self, !dragging, self.pendingCatalog else { return }
            self.pendingCatalog = false
            DispatchQueue.main.async { [weak self] in self?.reconcileLayout(); self?.reload() }
        }
        tableView.contextMenu = { [weak self] row in
            guard let self, self.rows.indices.contains(row), case .app(let entry) = self.rows[row] else { return nil }
            return self.appMenu(entry, app: self.layoutStore.layout.reference(for: entry, catalog: self.catalog.entries))
        }

        searchField.controlSize = .large
        searchField.font = .systemFont(ofSize: 14)
        searchField.delegate = self
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = true
        searchField.focusRingType = .none

        tableView.headerView = nil
        tableView.floatsGroupRows = false
        tableView.backgroundColor = .clear
        tableView.style = .plain
        tableView.gridStyleMask = []
        tableView.intercellSpacing = .zero
        tableView.rowSizeStyle = .custom
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("launcher"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.onScroll = { [weak self] in self?.grid.clearHoveredTile() }
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay

        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.lineBreakMode = .byTruncatingTail

        // Hairline separators handle light/dark appearance dynamically via LauncherHairlineView.

        footerButton.title = String(
            localized: "Applications",
            comment: "Button at the bottom of the launcher")
        footerButton.image = NSImage(
            systemSymbolName: "folder", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .regular))
        footerButton.imagePosition = .imageLeading
        footerButton.bezelStyle = .accessoryBarAction
        footerButton.isBordered = false
        footerButton.font = .systemFont(ofSize: 12, weight: .regular)
        footerButton.contentTintColor = NSColor.labelColor.withAlphaComponent(0.64)
        footerButton.refusesFirstResponder = true
        footerButton.target = self
        footerButton.action = #selector(openApplicationsFolder)

        footerCountLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        footerCountLabel.textColor = NSColor.labelColor.withAlphaComponent(0.34)

        buildPowerBar()

        for view in [footerButton, footerCountLabel, powerBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            footerContainer.addSubview(view)
        }

        for view in [
            searchField, pinButton, viewOptions,
            tabs, filterBar, toolboxFilterBar, allAppsCountLabel, topSeparator,
            scrollView, emptyLabel, scrollFade, undoToast,
            bottomSeparator, footerContainer,
        ] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(view)
        }

        let inset = Self.horizontalInset
        let footerHeight = footerContainer.heightAnchor.constraint(equalToConstant: Self.footerHeight)
        footerHeightConstraint = footerHeight

        func hiddenFilter(_ bar: NSStackView) -> [NSLayoutConstraint] {
            [bar.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
             bar.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: inset)]
        }
        func inlineFilter(_ bar: NSStackView) -> [NSLayoutConstraint] {
            [bar.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
             bar.leadingAnchor.constraint(greaterThanOrEqualTo: tabs.trailingAnchor, constant: 12),
             bar.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -inset),
             topSeparator.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 10)]
        }
        func stackedFilter(_ bar: NSStackView) -> [NSLayoutConstraint] {
            [bar.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6),
             bar.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: inset),
             topSeparator.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8)]
        }
        headerInlineConstraints = inlineFilter(filterBar) + hiddenFilter(toolboxFilterBar)
        headerStackedConstraints = stackedFilter(filterBar) + hiddenFilter(toolboxFilterBar)
        headerToolboxInlineConstraints = inlineFilter(toolboxFilterBar) + hiddenFilter(filterBar)
        headerToolboxStackedConstraints = stackedFilter(toolboxFilterBar) + hiddenFilter(filterBar)
        headerHiddenConstraints = hiddenFilter(filterBar) + hiddenFilter(toolboxFilterBar) + [
            topSeparator.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 10),
        ]
        headerCountConstraints = [
            allAppsCountLabel.leadingAnchor.constraint(greaterThanOrEqualTo: tabs.trailingAnchor, constant: 12),
        ]
        NSLayoutConstraint.activate(headerInlineConstraints)
        NSLayoutConstraint.activate([
            // Top Row 1: Search + Pin + Unified Options
            searchField.topAnchor.constraint(equalTo: effect.topAnchor, constant: 14),
            searchField.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: inset),
            searchField.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor, constant: -8),
            searchField.heightAnchor.constraint(equalToConstant: Self.searchHeight),

            pinButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            pinButton.trailingAnchor.constraint(equalTo: viewOptions.leadingAnchor, constant: -4),
            pinButton.widthAnchor.constraint(equalToConstant: 30),
            pinButton.heightAnchor.constraint(equalToConstant: 30),

            viewOptions.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            viewOptions.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -inset),
            viewOptions.widthAnchor.constraint(equalToConstant: 30),
            viewOptions.heightAnchor.constraint(equalToConstant: 30),

            // Top Row 2: Neutral Segmented Tabs (left) + Pure-text Scope Filter / Count (right)
            tabs.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            tabs.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: inset),
            tabs.heightAnchor.constraint(equalToConstant: 29),
            tabs.trailingAnchor.constraint(lessThanOrEqualTo: effect.trailingAnchor, constant: -inset),

            filterBar.trailingAnchor.constraint(lessThanOrEqualTo: effect.trailingAnchor, constant: -inset),
            toolboxFilterBar.trailingAnchor.constraint(lessThanOrEqualTo: effect.trailingAnchor, constant: -inset),
            allAppsCountLabel.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            allAppsCountLabel.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -inset),

            topSeparator.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            // The divider must never absorb the viewport height when another page changes its size.
            topSeparator.heightAnchor.constraint(equalToConstant: 1),

            // Middle scrollable content
            scrollView.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),

            scrollFade.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            scrollFade.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            scrollFade.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            scrollFade.heightAnchor.constraint(equalToConstant: 22),

            undoToast.centerXAnchor.constraint(equalTo: effect.centerXAnchor),
            undoToast.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -12),

            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: inset),
            emptyLabel.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -inset),

            // Bottom single-row footer
            bottomSeparator.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            bottomSeparator.heightAnchor.constraint(equalToConstant: 1),
            bottomSeparator.bottomAnchor.constraint(equalTo: footerContainer.topAnchor),

            footerContainer.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            footerContainer.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            footerContainer.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            footerHeight,

            footerButton.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: inset),
            footerButton.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor),

            footerCountLabel.leadingAnchor.constraint(equalTo: footerButton.trailingAnchor, constant: 6),
            footerCountLabel.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor),

            powerBar.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -inset),
            powerBar.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor),
            powerBar.leadingAnchor.constraint(greaterThanOrEqualTo: footerCountLabel.trailingAnchor, constant: 12),
        ])

        if let toolbox {
            let view = toolbox.makePanelView()
            view.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
                view.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            ])
            view.isHidden = true
            toolboxView = view
        }

        borderOverlay.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(borderOverlay)
        NSLayoutConstraint.activate([
            borderOverlay.topAnchor.constraint(equalTo: effect.topAnchor),
            borderOverlay.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            borderOverlay.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            borderOverlay.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
        ])
    }

    private func buildFilterBar() {
        filterBar.orientation = .horizontal
        filterBar.alignment = .centerY
        filterBar.spacing = 12

        let specs: [(DesktopFilter, String)] = [
            (.all, String(localized: "All")),
            (.favorites, String(localized: "Favourites")),
            (.recentApps, String(localized: "Recent Apps")),
        ]
        filterButtons = specs.enumerated().map { index, spec in
            let pill = LauncherFilterPill(title: spec.1)
            pill.tag = index
            pill.target = self
            pill.action = #selector(filterButtonClicked(_:))
            filterBar.addArrangedSubview(pill)
            return (spec.0, pill)
        }
        syncFilterButtons()
    }

    private func syncFilterButtons() {
        for entry in filterButtons {
            entry.button.isSelectedPill = (entry.filter == desktopFilter)
        }
    }

    @objc private func filterButtonClicked(_ sender: NSButton) {
        guard filterButtons.indices.contains(sender.tag) else { return }
        let chosen = filterButtons[sender.tag].filter
        desktopFilter = (chosen == desktopFilter && chosen != .all) ? .all : chosen
        desktopSelected = true
        folderID = nil
        searchField.stringValue = ""
        reload()
        panel.makeFirstResponder(searchField)
        scrollToTop()
    }

    private func buildToolboxFilterBar() {
        toolboxFilterBar.orientation = .horizontal
        toolboxFilterBar.alignment = .centerY
        toolboxFilterBar.spacing = 12
        toolboxFilterBar.isHidden = true

        let specs: [(Bool, String, Bool)] = [
            (false, String(localized: "All"), false),
            (true, String(localized: "Running"), true),
        ]
        toolboxFilterButtons = specs.enumerated().map { index, spec in
            let pill = LauncherFilterPill(title: spec.1, showsStatusDot: spec.2)
            pill.tag = index
            pill.target = self
            pill.action = #selector(toolboxFilterButtonClicked(_:))
            toolboxFilterBar.addArrangedSubview(pill)
            return (spec.0, pill)
        }
        syncToolboxFilterButtons()
    }

    private func syncToolboxFilterButtons() {
        let runningOnly = toolbox?.runningOnly ?? false
        for entry in toolboxFilterButtons {
            entry.button.isSelectedPill = (entry.runningOnly == runningOnly)
        }
    }

    @objc private func toolboxFilterButtonClicked(_ sender: NSButton) {
        guard toolboxFilterButtons.indices.contains(sender.tag), let toolbox else { return }
        toolbox.runningOnly = toolboxFilterButtons[sender.tag].runningOnly
        syncToolboxFilterButtons()
    }

    /// Compact macOS HIG footer power cluster: direct Sleep button + subtle vertical divider +
    /// upward power menu (`Sleep`, `Log Out…`, `Restart…`, `Shut Down…`).
    private func buildPowerBar() {
        powerBar.orientation = .horizontal
        powerBar.alignment = .centerY
        powerBar.spacing = 6

        let sleepButton = NSButton()
        sleepButton.image = NSImage(
            systemSymbolName: PowerAction.sleep.symbolName,
            accessibilityDescription: PowerAction.sleep.searchName)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        sleepButton.imagePosition = .imageOnly
        sleepButton.isBordered = false
        sleepButton.contentTintColor = NSColor.labelColor.withAlphaComponent(0.62)
        sleepButton.toolTip = PowerAction.sleep.title
        sleepButton.setAccessibilityLabel(PowerAction.sleep.searchName)
        sleepButton.refusesFirstResponder = true
        sleepButton.target = self
        sleepButton.action = #selector(sleepButtonClicked)
        sleepButton.translatesAutoresizingMaskIntoConstraints = false
        sleepButton.widthAnchor.constraint(equalToConstant: 26).isActive = true
        sleepButton.heightAnchor.constraint(equalToConstant: 26).isActive = true

        let divider = LauncherHairlineView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 14).isActive = true

        powerMenuButton.image = Self.makePowerMenuImage()
        powerMenuButton.title = ""
        powerMenuButton.imagePosition = .imageOnly
        powerMenuButton.isBordered = false
        powerMenuButton.contentTintColor = NSColor.labelColor.withAlphaComponent(0.62)
        powerMenuButton.toolTip = String(localized: "Power Options")
        powerMenuButton.setAccessibilityLabel(String(localized: "Power Options"))
        powerMenuButton.refusesFirstResponder = true
        powerMenuButton.target = self
        powerMenuButton.action = #selector(showPowerMenu)
        powerMenuButton.translatesAutoresizingMaskIntoConstraints = false
        powerMenuButton.widthAnchor.constraint(equalToConstant: 32).isActive = true
        powerMenuButton.heightAnchor.constraint(equalToConstant: 26).isActive = true

        powerBar.addArrangedSubview(sleepButton)
        powerBar.addArrangedSubview(divider)
        powerBar.addArrangedSubview(powerMenuButton)
    }

    private static func makePowerMenuImage() -> NSImage {
        let power = NSImage(systemSymbolName: "power", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
        let chevron = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))
        let powerSize = power?.size ?? NSSize(width: 13, height: 13)
        let chevronSize = chevron?.size ?? NSSize(width: 9, height: 6)
        let gap: CGFloat = 3
        let totalWidth = ceil(powerSize.width + gap + chevronSize.width)
        let totalHeight = ceil(max(powerSize.height, chevronSize.height))
        let composite = NSImage(size: NSSize(width: totalWidth, height: totalHeight), flipped: false) { _ in
            power?.draw(in: NSRect(
                x: 0,
                y: round((totalHeight - powerSize.height) / 2),
                width: powerSize.width,
                height: powerSize.height))
            chevron?.draw(in: NSRect(
                x: powerSize.width + gap,
                y: round((totalHeight - chevronSize.height) / 2),
                width: chevronSize.width,
                height: chevronSize.height))
            return true
        }
        composite.isTemplate = true
        return composite
    }

    @objc private func sleepButtonClicked() {
        performPowerAction(.sleep)
    }

    @objc private func showPowerMenu() {
        let menu = managedMenu()
        menu.addItem(powerMenuItem(.sleep))
        menu.addItem(powerMenuItem(.logOut))
        menu.addItem(.separator())
        menu.addItem(powerMenuItem(.restart))
        menu.addItem(powerMenuItem(.shutDown))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: powerMenuButton.bounds.height + 6), in: powerMenuButton)
    }

    private func powerMenuItem(_ action: PowerAction) -> NSMenuItem {
        let item = command(action.title) { [weak self] in
            self?.performPowerAction(action)
        }
        item.image = NSImage(systemSymbolName: action.symbolName, accessibilityDescription: action.searchName)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .regular))
        return item
    }

    private func performPowerAction(_ action: PowerAction) {
        // Closed first: the confirmation alert has to outlive the panel it was asked from.
        close(didLaunch: true)
        power.perform(action)
    }
}
