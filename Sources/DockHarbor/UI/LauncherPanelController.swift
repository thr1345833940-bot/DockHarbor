import AppKit
import Combine
import UniformTypeIdentifiers
import TrashKit

/// The launcher popup: a search field, a grouped list of apps, and a way into the Applications
/// folder. The Start button's menu.
///
/// It was an `NSMenu` until it needed a search field (§5.15). A menu runs its own event-tracking
/// loop and keeps the keyboard for itself, so no view inside one can be the first responder; the
/// only way to let the user type is to own the window. What that costs is edge-aware placement and
/// keyboard navigation, both of which are written out below and neither of which is large.
@MainActor
final class LauncherPanelController: NSObject, ObservableObject {
    /// Wide enough for a long app name at 14pt without turning into a file browser.
    private static let width: CGFloat = 740
    private static let rowHeight: CGFloat = 40
    private static let headerHeight: CGFloat = 28
    private static let iconSize: CGFloat = 28
    private static let searchHeight: CGFloat = 30
    private static let footerHeight: CGFloat = 34
    /// The row of power buttons above the footer.
    private static let powerHeight: CGFloat = 34
    private static let padding: CGFloat = 8
    /// Clear of the bar, in the way the system's own menus stand clear of the menu bar.
    private static let gap: CGFloat = 6
    private static let screenMargin: CGFloat = 8
    private static let emptyHeight: CGFloat = 64
    /// A click on the launcher button that arrives just after the panel lost key is the *same*
    /// click that dismissed it, and must not reopen what it just closed.
    private static let reopenGuard: TimeInterval = 0.25

    /// Supplied by the model: "favourites" means the apps pinned to the bar.
    var favorites: () -> [URL] = { [] }
    var source: AppsMenuSource = .allApps
    /// Whether All Apps also lists settings panes, folders and the power actions.
    var showsSystemItems = true
    /// The settings button's action. With the menu-bar icon hidden this is the only way in, so it
    /// lives here rather than behind a right-click.
    var onShowSettings: (() -> Void)?

    private let catalog: AppCatalogService
    private let recents: RecentAppsService

    private let panel = LauncherPanel()
    private let searchField = NSSearchField()
    private let settingsButton = NSButton()
    private let scrollView = LauncherDesktopScrollView()
    private let tableView = LauncherCatalogTable()
    private let grid = LauncherGridView()
    private let tabs = NSSegmentedControl(labels: [String(localized: "Launcher Desktop"), String(localized: "All Apps")],
                                          trackingMode: .selectOne, target: nil, action: nil)
    private let filterBar = NSStackView()
    private var filterButtons: [(filter: DesktopFilter, button: LauncherFilterPill)] = []
    private var filterBarHeight: NSLayoutConstraint?
    private var filterBarTop: NSLayoutConstraint?
    private let viewOptions = NSButton()
    private let folderBackButton = NSButton()
    private let layoutStore: LauncherLayoutStore
    private var desktopSelected = true
    private var desktopFilter: DesktopFilter = .all
    private var displayedDesktopItems: [LauncherItem] = []
    private var displayedDesktopCatalog: [CatalogEntry] = []
    private var folderID: UUID?
    private var savedDesktopScrollOrigin = NSPoint.zero
    private var menuDepth = 0
    private var modalDepth = 0
    private var pendingCatalog = false
    private var isLayingOut = false
    private var listSource: AppsMenuSource = .allApps
    private var rememberedSize = NSSize(width: 740, height: 550)
    private var persistedSize = NSSize(width: 740, height: 550)
    @Published private(set) var centerPanel = false
    @Published private(set) var extraScanPaths: [String] = []
    private let footerButton = NSButton()
    private let powerBar = NSStackView()
    private let power = PowerService()
    /// Collapsed to nothing rather than merely hidden, so the panel loses the height too.
    private var powerBarHeight: NSLayoutConstraint?
    private let emptyLabel = NSTextField(labelWithString: "")

    private enum DesktopFilter: Equatable {
        case all
        case favorites
        case recentApps
    }

    private enum Row {
        case header(String)
        case app(CatalogEntry)
    }
    private var rows: [Row] = []

    private var anchor = NSRect.zero
    private var barFrame = NSRect.zero
    private var edge = BarEdge.bottom
    private var anchorScreen: NSScreen?
    private var onDismiss: (() -> Void)?
    /// Restored when the launcher closes without launching anything, so a stray Escape does not
    /// leave the user typing into an agent that owns no windows.
    private var previousApp: NSRunningApplication?
    private var lastClose = Date.distantPast
    private var isTearingDown = false

    var isVisible: Bool { panel.isVisible }

    init(catalog: AppCatalogService, recents: RecentAppsService, layoutStore: LauncherLayoutStore = LauncherLayoutStore()) {
        self.layoutStore = layoutStore
        self.catalog = catalog
        self.recents = recents
        super.init()
        buildPanel()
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
            if self.panel.isVisible { self.reload() }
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
        return true
    }

    func close(didLaunch: Bool = false) {
        guard panel.isVisible else { return }
        persistPanelSizeIfNeeded()
        isTearingDown = true
        grid.cancelDrag()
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
            // The power actions have a row of buttons of their own, permanently on screen, so a
            // section for them as well would be the same four things twice. They still answer to
            // what you type: "restart" should find Restart whether or not you can see it.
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

    private var showingDesktop: Bool {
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

    private func reload() {
        guard !grid.isDragging else { pendingCatalog = true; return }
        let searchActive = !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        tabs.selectedSegment = desktopSelected ? 0 : 1
        let filterSource: AppsMenuSource = switch desktopFilter {
        case .all: .allApps
        case .favorites: .favorites
        case .recentApps: .recentApps
        }
        let placeholderSource = desktopSelected ? filterSource : listSource
        searchField.placeholderString = String(localized: "Search \(placeholderSource.title)")
        powerBar.isHidden = !showsSystemItems
        powerBarHeight?.constant = showsSystemItems ? Self.powerHeight : 0
        let layout = layoutStore.layout
        viewOptions.isHidden = false
        let showFilterBar = showingDesktop
        filterBar.isHidden = !showFilterBar
        filterBarHeight?.constant = showFilterBar ? 26 : 0
        filterBarTop?.constant = showFilterBar ? 6 : 0
        syncFilterButtons()
        if desktopFilter != .all { folderID = nil }
        // Folder title & close affordance now live inside the One UI pop-up header itself.
        folderBackButton.isHidden = true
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

    private func scrollToTop() {
        scrollTo(.zero)
    }

    private func scrollTo(_ origin: NSPoint) {
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        scrollView.contentView.needsDisplay = true
    }

    func refreshIcons() {
        if grid.isDragging || menuDepth > 0 || modalDepth > 0 { pendingCatalog = true; return }
        if panel.isVisible { reload() }
    }

    private func refreshGrid() {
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
            savedColumns: showingAllDesktop ? layoutStore.layout.gridColumns : nil)
    }

    private func persistPanelSizeIfNeeded() {
        guard rememberedSize != persistedSize else { return }
        persistedSize = rememberedSize
        UserDefaults.standard.set(NSStringFromSize(rememberedSize), forKey: "launcherPanelSize")
    }

    private func reconcileLayout() {
        var next = layoutStore.layout
        next.includeInstalledApps(catalog.entries)
        if next != layoutStore.layout { saveLayout(next, reload: false) }
    }

    private func saveLayout(_ layout: LauncherLayout, reload shouldReload: Bool = true, parent: NSWindow? = nil, backingUpCurrent: Bool = false) {
        do { try layoutStore.save(layout, backingUpCurrent: backingUpCurrent) }
        catch {
            NSLog("DockHarbor: launcher layout could not be saved: \(error)")
            if shouldReload && panel.isVisible { reload() }
            showMessage(String(localized: "Could not save desktop layout"), detail: error.localizedDescription, parent: parent)
            return
        }
        if extraScanPaths != layout.extraScanPaths { extraScanPaths = layout.extraScanPaths }
        catalog.configure(extraPaths: layout.extraScanPaths)
        if shouldReload && panel.isVisible { reload() }
    }

    private func editLayout(parent: NSWindow? = nil, _ edit: (inout LauncherLayout) -> Void) {
        var next = layoutStore.layout
        edit(&next)
        saveLayout(next, parent: parent)
    }

    private var emptyMessage: String {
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
    private func icon(for entry: CatalogEntry) -> NSImage {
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

    private func moveSelection(by step: Int) {
        guard !showingDesktop else { return }
        let current = tableView.selectedRow
        let start = current < 0 ? (step > 0 ? 0 : rows.count - 1) : current + step
        // Stopping at the ends rather than wrapping: the list is grouped and long, and a jump from
        // Utilities back to Books reads as a glitch.
        if let row = appRow(from: start, step: step) { select(row) }
    }

    private func activateSelection() {
        guard !showingDesktop, rows.indices.contains(tableView.selectedRow),
              case .app(let entry) = rows[tableView.selectedRow] else { return }
        perform(entry)
    }

    private func perform(_ entry: CatalogEntry) {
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
            // The launcher closes first either way: a confirmation sheet belonging to a panel that
            // is about to vanish would go with it, and the alert has to outlive the list.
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

    @objc private func showSettings() {
        // `didLaunch` here means "we are handing the front to someone else": the settings window is
        // about to take it, so putting the previously frontmost app back would fight with it.
        close(didLaunch: true)
        onShowSettings?()
    }

    // MARK: - Geometry

    private func height(for row: Row) -> CGFloat {
        switch row {
        case .header: Self.headerHeight
        case .app: Self.rowHeight
        }
    }

    /// Anchored to the inward edge of the launcher button, then clamped into the screen — the same
    /// rule `ItemView.present(_:)` used to get from `NSMenu` for free.
    private func layoutPanel() {
        guard !isLayingOut else { return }
        isLayingOut = true
        defer { isLayingOut = false }
        let visible = (anchorScreen ?? panel.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let safe = LauncherPanelGeometry.safeArea(visible: visible, bar: barFrame, edge: edge,
                                                  margin: Self.screenMargin, gap: Self.gap)
        let frame = LauncherPanelGeometry.frame(safe: safe, anchor: anchor, edge: edge,
                                               preferred: rememberedSize, centered: centerPanel)
        // The minimum is a preference, not a reason to overlap the dock on a small screen.
        panel.minSize = NSSize(width: min(340, safe.width), height: min(300, safe.height))
        panel.maxSize = safe.size
        if panel.frame != frame { panel.setFrame(frame, display: panel.isVisible) }
    }

    // MARK: - Construction

    private func buildPanel() {
        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        panel.contentView = effect
        panel.delegate = self
        panel.minSize = NSSize(width: 340, height: 300)

        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.selectedSegment = 0
        tabs.segmentStyle = .rounded
        folderBackButton.target = self
        folderBackButton.action = #selector(backToDesktop)
        folderBackButton.isBordered = false
        folderBackButton.font = .systemFont(ofSize: 12, weight: .medium)
        viewOptions.image = NSImage(
            systemSymbolName: "ellipsis.circle",
            accessibilityDescription: String(localized: "Desktop Options"))?
            .withSymbolConfiguration(.init(pointSize: 19, weight: .medium))
        viewOptions.imagePosition = .imageOnly
        viewOptions.bezelStyle = .accessoryBarAction
        viewOptions.contentTintColor = .secondaryLabelColor
        viewOptions.target = self
        viewOptions.action = #selector(showOptions)
        viewOptions.isBordered = false
        viewOptions.toolTip = String(localized: "Desktop Options")
        buildFilterBar()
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

        footerButton.title = String(
            localized: "Open Applications Folder",
            comment: "Button at the bottom of the launcher")
        footerButton.image = NSImage(
            systemSymbolName: "folder", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        footerButton.imagePosition = .imageLeading
        footerButton.bezelStyle = .accessoryBarAction
        footerButton.isBordered = false
        footerButton.font = .systemFont(ofSize: 13)
        footerButton.contentTintColor = .secondaryLabelColor
        footerButton.target = self
        footerButton.action = #selector(openApplicationsFolder)

        settingsButton.image = NSImage(
            systemSymbolName: "gearshape",
            accessibilityDescription: String(
                localized: "Settings", comment: "Name of the settings window"))?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        settingsButton.imagePosition = .imageOnly
        settingsButton.bezelStyle = .accessoryBarAction
        settingsButton.isBordered = false
        settingsButton.contentTintColor = .secondaryLabelColor
        settingsButton.toolTip = String(
            localized: "DockHarbor Settings", comment: "Tooltip on the launcher's settings button")
        settingsButton.setAccessibilityLabel(String(
            localized: "Settings", comment: "Name of the settings window"))
        // A search field swallows Tab and the list is driven from it; keeping the button out of the
        // key loop stops Tab from quietly moving focus off the field mid-search.
        settingsButton.refusesFirstResponder = true
        settingsButton.target = self
        settingsButton.action = #selector(showSettings)

        buildPowerBar()

        let separator = NSBox()
        separator.boxType = .separator

        for view in
            [searchField, settingsButton, scrollView, emptyLabel, separator, powerBar, footerButton,
             tabs, filterBar, folderBackButton, viewOptions]
            as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(view)
        }

        let padding = Self.padding
        let filterHeight = filterBar.heightAnchor.constraint(equalToConstant: 26)
        let filterTop = filterBar.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6)
        filterBarHeight = filterHeight
        filterBarTop = filterTop

        NSLayoutConstraint.activate([
            searchField.bottomAnchor.constraint(equalTo: powerBar.topAnchor, constant: -padding),
            searchField.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: padding),
            searchField.trailingAnchor.constraint(
                equalTo: settingsButton.leadingAnchor, constant: -padding / 2),
            searchField.heightAnchor.constraint(equalToConstant: Self.searchHeight),

            settingsButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            settingsButton.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -padding),
            settingsButton.widthAnchor.constraint(equalToConstant: Self.searchHeight),
            settingsButton.heightAnchor.constraint(equalToConstant: Self.searchHeight),

            tabs.topAnchor.constraint(equalTo: effect.topAnchor, constant: padding),
            tabs.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: padding),
            tabs.heightAnchor.constraint(equalToConstant: 30),
            viewOptions.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -padding),
            viewOptions.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            viewOptions.widthAnchor.constraint(equalToConstant: 32),
            viewOptions.heightAnchor.constraint(equalToConstant: 30),
            folderBackButton.trailingAnchor.constraint(equalTo: viewOptions.leadingAnchor, constant: -8),
            folderBackButton.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            folderBackButton.leadingAnchor.constraint(greaterThanOrEqualTo: tabs.trailingAnchor, constant: 5),

            filterTop,
            filterBar.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: padding),
            filterBar.trailingAnchor.constraint(lessThanOrEqualTo: effect.trailingAnchor, constant: -padding),
            filterHeight,

            scrollView.topAnchor.constraint(equalTo: filterBar.bottomAnchor, constant: padding),
            scrollView.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: separator.topAnchor),

            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: padding),
            emptyLabel.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -padding),

            separator.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: searchField.topAnchor, constant: -padding),

            powerBar.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: padding),
            powerBar.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -padding),
            powerBar.bottomAnchor.constraint(equalTo: footerButton.topAnchor),

            footerButton.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: padding + 4),
            footerButton.trailingAnchor.constraint(lessThanOrEqualTo: effect.trailingAnchor, constant: -padding),
            footerButton.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            footerButton.heightAnchor.constraint(equalToConstant: Self.footerHeight),
        ])

        let height = powerBar.heightAnchor.constraint(equalToConstant: Self.powerHeight)
        height.isActive = true
        powerBarHeight = height
    }

    private func buildFilterBar() {
        filterBar.orientation = .horizontal
        filterBar.alignment = .centerY
        filterBar.spacing = 6

        let specs: [(DesktopFilter, String, String)] = [
            (.all, String(localized: "All"), "square.grid.2x2"),
            (.favorites, String(localized: "Favourites"), "star.fill"),
            (.recentApps, String(localized: "Recent Apps"), "clock"),
        ]
        filterButtons = specs.enumerated().map { index, spec in
            let pill = LauncherFilterPill(title: spec.1, symbolName: spec.2)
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

    /// Sleep, Log Out, Restart and Shut Down as a permanent row, rather than four rows in a list you
    /// have to scroll to the bottom of.
    ///
    /// Icon-only and evenly spread, so the row reads as a strip of controls rather than as more
    /// list. Every one of them names itself in a tooltip, because a power symbol and a restart
    /// symbol are not worth guessing between.
    private func buildPowerBar() {
        powerBar.orientation = .horizontal
        powerBar.distribution = .fillEqually
        powerBar.spacing = 0

        for (index, action) in PowerAction.allCases.enumerated() {
            let button = NSButton()
            button.image = NSImage(
                systemSymbolName: action.symbolName, accessibilityDescription: action.searchName)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            button.imagePosition = .imageOnly
            button.bezelStyle = .accessoryBarAction
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = action.title
            button.setAccessibilityLabel(action.searchName)
            // The search field owns the keyboard the whole time the launcher is open; letting Tab
            // reach these would move focus off the field mid-search.
            button.refusesFirstResponder = true
            button.tag = index
            button.target = self
            button.action = #selector(powerButtonClicked(_:))
            powerBar.addArrangedSubview(button)
        }
    }

    @objc private func powerButtonClicked(_ sender: NSButton) {
        guard PowerAction.allCases.indices.contains(sender.tag) else { return }
        let action = PowerAction.allCases[sender.tag]
        // Closed first: the confirmation alert has to outlive the panel it was asked from.
        close(didLaunch: true)
        power.perform(action)
    }
}

// MARK: - Window

extension LauncherPanelController: NSWindowDelegate {
    /// Clicking anywhere else — another app, the desktop, the bar — dismisses, which is what a menu
    /// does and what the user expects from something that took their focus.
    func windowDidResignKey(_ notification: Notification) {
        guard !isTearingDown, !grid.isDragging, menuDepth == 0, modalDepth == 0 else { return }
        close()
    }

    func windowDidResize(_ notification: Notification) {
        guard !isLayingOut else { return }
        rememberedSize = panel.frame.size
        layoutPanel()
        refreshGrid()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        persistPanelSizeIfNeeded()
    }
}

// MARK: - Search field

extension LauncherPanelController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        reload()
    }

    /// The search field keeps the first responder the whole time the launcher is open, so the keys
    /// that drive the list have to be borrowed from it here.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            activateSelection()
        case #selector(NSResponder.cancelOperation(_:)):
            // Escape backs out one step at a time: clear the search, then close.
            if searchField.stringValue.isEmpty {
                if folderID != nil { backToDesktop() }
                else { close() }
            } else {
                searchField.stringValue = ""
                reload()
            }
        default:
            return false
        }
        return true
    }
}

// MARK: - List

extension LauncherPanelController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        height(for: rows[row])
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .header = rows[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        LauncherRowView()
    }

    func tableView(
        _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
    ) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let identifier = NSUserInterfaceItemIdentifier("header")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
                ?? LauncherHeaderCell(identifier: identifier)
            cell.textField?.stringValue = title
            return cell
        case .app(let entry):
            let identifier = NSUserInterfaceItemIdentifier("app")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
                ?? LauncherAppCell(identifier: identifier, iconSize: Self.iconSize)
            cell.textField?.stringValue = entry.name
            cell.imageView?.image = icon(for: entry)
            return cell
        }
    }
}

// MARK: - Cells

/// Draws its own selection so the highlight is a rounded pill like a menu's, and reports itself as
/// emphasized whatever the first responder is — the search field holds that the whole time, and an
/// unemphasized grey highlight would read as "this list is not listening".
private final class LauncherRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set { _ = newValue }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 2), xRadius: 6, yRadius: 6).fill()
    }

    /// A group row is drawn as an opaque gradient slab with a rule under it — a source-list look
    /// that reads as a seam across the blur here. The panel's own material is the background.
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSeparator(in dirtyRect: NSRect) {}
}

private final class LauncherAppCell: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier, iconSize: CGFloat) {
        super.init(frame: .zero)
        self.identifier = identifier

        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 14)
        label.lineBreakMode = .byTruncatingTail
        imageView = image
        textField = label

        for view in [image, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: iconSize),
            image.heightAnchor.constraint(equalToConstant: iconSize),

            label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            textField?.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
        }
    }
}

private final class LauncherHeaderCell: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        textField = label

        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A heading is not selectable, so it must never take the emphasized text colour.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { textField?.textColor = .secondaryLabelColor }
    }
}

// MARK: - Desktop and management

private extension LauncherPanelController {
    @objc func tabChanged() {
        desktopSelected = tabs.selectedSegment == 0
        if !desktopSelected { listSource = .allApps }
        folderID = nil
        searchField.stringValue = ""
        reload()
        panel.makeFirstResponder(searchField)
        scrollToTop()
    }

    func openFolder(_ id: UUID) {
        if folderID == nil && showingDesktop {
            savedDesktopScrollOrigin = scrollView.contentView.bounds.origin
        }
        folderID = id
        reload()
    }

    func renameFolder(_ folder: LauncherFolder) {
        let targetID = folder.id
        requestName(String(localized: "Rename Folder"), current: folder.title) { [weak self] name in
            self?.editLayout { layout in
                guard case .folder(var current)? = layout.items.first(where: { $0.id == targetID }) else { return }
                current.title = name
                layout.updateFolder(current)
            }
        }
    }

    @objc func backToDesktop() {
        let restore = savedDesktopScrollOrigin
        folderID = nil
        reload()
        scrollTo(restore)
    }

    func openDesktopApp(_ app: LauncherApplication) {
        if let entry = app.resolve(in: displayedDesktopCatalog), let url = entry.url,
           FileManager.default.fileExists(atPath: url.path) {
            perform(entry)
            return
        }
        let directURL = URL(fileURLWithPath: app.path)
        if !app.path.isEmpty, FileManager.default.fileExists(atPath: directURL.path) {
            perform(CatalogEntry(url: directURL, name: app.name))
            return
        }
        showMessage(String(localized: "Application unavailable"), detail: app.name)
    }

}

extension LauncherPanelController {
    func dropItem(_ id: UUID, drop: LauncherGridView.Drop) {
        guard drop.target != nil || drop.outsideFolder || drop.exactBefore || drop.gridTarget != nil else { return }
        let parent = folderID
        if parent == nil && !drop.merge, let targetPoint = drop.gridTarget {
            let cols = drop.gridColumns ?? grid.currentColumns
            editLayout { layout in
                if let solved = drop.solvedPlacements,
                   solved.count == layout.items.count,
                   Set(solved.map(\.id)) == Set(layout.items.map(\.id)) {
                    layout.applyPlacements(solved, columns: cols)
                } else {
                    let base = LauncherGridSolver.resolvePlacements(
                        items: layout.items,
                        positions: layout.positions,
                        savedColumns: layout.gridColumns,
                        columns: cols)
                    let solved = LauncherGridSolver.solveMove(
                        draggedID: id, to: targetPoint, in: base, columns: cols)
                    layout.applyPlacements(solved, columns: cols)
                }
            }
            return
        }
        if drop.exactBefore && parent == nil {
            editLayout { $0.reorder(id, before: drop.target) }
            return
        }
        let layout = layoutStore.layout
        let ids = parent.flatMap { folder in
            layout.items.first { $0.id == folder }?.applications.map(\.id)
        } ?? layout.items.map(\.id)
        let destination = drop.target.flatMap { target -> UUID? in
            guard drop.after, let index = ids.firstIndex(of: target) else { return target }
            return index + 1 < ids.count ? ids[index + 1] : nil
        }
        if let app = layout.applications.first(where: { $0.id == id }), parent != nil {
            if drop.outsideFolder {
                folderID = nil
                if let targetPoint = drop.gridTarget {
                    let cols = drop.gridColumns ?? grid.currentColumns
                    editLayout { layout in
                        let priorBase = LauncherGridSolver.resolvePlacements(
                            items: layout.items,
                            positions: layout.positions,
                            savedColumns: layout.gridColumns,
                            columns: cols)
                        layout.applyPlacements(priorBase, columns: cols)
                        layout.moveApp(app, to: nil, before: nil)
                        if let solved = drop.solvedPlacements,
                           solved.count == layout.items.count,
                           Set(solved.map(\.id)) == Set(layout.items.map(\.id)) {
                            layout.applyPlacements(solved, columns: cols)
                        } else {
                            let baseWithApp = LauncherGridSolver.resolvePlacements(
                                items: layout.items,
                                positions: layout.positions,
                                savedColumns: cols,
                                columns: cols)
                            let solved = LauncherGridSolver.solveMove(
                                draggedID: app.id, to: targetPoint, in: baseWithApp, columns: cols)
                            layout.applyPlacements(solved, columns: cols)
                        }
                    }
                } else {
                    let root = layout.items.map(\.id)
                    let target = drop.target.flatMap { id -> UUID? in
                        guard drop.after, let index = root.firstIndex(of: id) else { return id }
                        return index + 1 < root.count ? root[index + 1] : nil
                    }
                    editLayout { $0.moveApp(app, to: nil, before: target) }
                }
            } else {
                editLayout { $0.moveApp(app, to: parent, before: destination) }
            }
        } else if drop.merge, let target = drop.target,
                  layout.applications.contains(where: { $0.id == id }) {
            let cols = grid.currentColumns
            editLayout { layout in
                if layout.positions.isEmpty {
                    let base = LauncherGridSolver.resolvePlacements(
                        items: layout.items,
                        positions: layout.positions,
                        savedColumns: layout.gridColumns,
                        columns: cols)
                    layout.applyPlacements(base, columns: cols)
                }
                layout.merge(id, into: target, title: String(localized: "New Folder"))
            }
        } else {
            editLayout { $0.reorder(id, before: destination) }
        }
    }

}

private extension LauncherPanelController {
    @objc func showOptions() {
        let menu = managedMenu()
        menu.addItem(command(String(localized: "New Folder")) { [weak self] in self?.newFolder() })
        menu.addItem(.separator())
        menu.addItem(command(String(localized: "Add Application Scan Folder")) { [weak self] in self?.addScanFolder() })
        for path in layoutStore.layout.extraScanPaths {
            menu.addItem(command(String(localized: "Remove Scan Folder") + " · " + URL(fileURLWithPath: path).lastPathComponent) { [weak self] in
                self?.removeScanFolder(path)
            })
        }
        menu.addItem(command(String(localized: "Export Desktop Layout")) { [weak self] in self?.exportDesktop() })
        menu.addItem(command(String(localized: "Import Desktop Layout")) { [weak self] in self?.importDesktop() })
        let center = command(String(localized: "Center Launcher")) { [weak self] in
            guard let self else { return }
            self.setCentered(!self.centerPanel)
        }
        center.state = centerPanel ? .on : .off
        menu.addItem(center)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: viewOptions.bounds.height), in: viewOptions)
    }

    func newFolder() {
        requestName(String(localized: "New Folder"), current: String(localized: "New Folder")) { [weak self] name in
            guard let self else { return }
            self.desktopSelected = true
            self.desktopFilter = .all
            self.folderID = nil
            self.searchField.stringValue = ""
            let cols = self.grid.currentColumns
            self.editLayout { layout in
                layout.items.append(.folder(LauncherFolder(title: name, style: .small1x1, apps: [])))
                if !layout.positions.isEmpty {
                    let resolved = LauncherGridSolver.resolvePlacements(
                        items: layout.items,
                        positions: layout.positions,
                        savedColumns: layout.gridColumns,
                        columns: cols)
                    layout.applyPlacements(resolved, columns: cols)
                }
            }
        }
    }

    func showGridMenu(id: UUID, view: NSView, event: NSEvent) {
        let layout = layoutStore.layout
        let menu: NSMenu
        if case .folder(let folder)? = layout.items.first(where: { $0.id == id }) {
            menu = folderMenu(folder)
        } else if let app = layout.applications.first(where: { $0.id == id })
            ?? displayedDesktopItems.flatMap(\.applications).first(where: { $0.id == id }) {
            if let entry = app.resolve(in: displayedDesktopCatalog) {
                menu = appMenu(entry, app: layout.applications.first(where: { $0.id == app.id }))
            } else {
                menu = managedMenu()
                menu.addItem(command(String(localized: "Remove from Desktop")) { [weak self] in
                    self?.editLayout { $0.removeApp(app.id) }
                })
            }
        } else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    func folderMenu(_ folder: LauncherFolder) -> NSMenu {
        let folderID = folder.id
        let menu = managedMenu()
        menu.addItem(command(String(localized: "Open Folder")) { [weak self] in
            self?.openFolder(folderID)
        })
        menu.addItem(command(String(localized: "Rename Folder")) { [weak self] in
            self?.renameFolder(folder)
        })
        let sizes = NSMenu()
        for style in LauncherFolderStyle.allCases {
            let item = command(style.label) { [weak self] in
                guard let self else { return }
                let cols = self.grid.currentColumns
                self.grid.animateNextLayoutChange()
                self.editLayout { layout in
                    guard case .folder(var current)? = layout.items.first(where: { $0.id == folderID }) else { return }
                    let base = LauncherGridSolver.resolvePlacements(
                        items: layout.items,
                        positions: layout.positions,
                        savedColumns: layout.gridColumns,
                        columns: cols)
                    current.style = style
                    layout.updateFolder(current)
                    let solved = LauncherGridSolver.solveResize(
                        folderID: folderID,
                        newSpan: (style.columns, style.rows),
                        in: base,
                        columns: cols)
                    layout.applyPlacements(solved, columns: cols)
                }
            }
            item.state = style == folder.style ? .on : .off
            sizes.addItem(item)
        }
        let size = NSMenuItem(title: String(localized: "Folder Size"), action: nil, keyEquivalent: "")
        size.submenu = sizes
        menu.addItem(size)
        menu.addItem(command(String(localized: "Delete Folder")) { [weak self] in
            self?.folderID = nil
            self?.editLayout { $0.dissolve(folderID) }
        })
        return menu
    }

    func appMenu(_ entry: CatalogEntry, app: LauncherApplication?) -> NSMenu {
        let menu = managedMenu()
        menu.addItem(command(String(localized: "Open")) { [weak self] in self?.perform(entry) })
        guard case .launch(let url) = entry.action else { return menu }
        menu.addItem(command(String(localized: "Show in Finder")) { [weak self] in
            NSWorkspace.shared.activateFileViewerSelecting([url])
            self?.close(didLaunch: true)
        })
        let running = runningApps(at: url)
        if !running.isEmpty {
            menu.addItem(command(String(localized: "Quit")) { running.forEach { _ = $0.terminate() } })
            menu.addItem(command(String(localized: "Force Quit")) { [weak self] in
                self?.confirmForceQuit(entry, running: running)
            })
        }
        menu.addItem(command(String(localized: "Application Information")) { [weak self] in
            self?.showApplicationInfo(entry)
        })
        menu.addItem(.separator())
        if let app {
            if layoutStore.layout.items.contains(where: { item in
                if case .folder(let folder) = item { return folder.apps.contains(where: { $0.id == app.id }) }
                return false
            }) {
                menu.addItem(command(String(localized: "Move to Desktop")) { [weak self] in
                    self?.editLayout { $0.moveApp(app, to: nil) }
                })
            }
        } else {
            menu.addItem(command(String(localized: "Add to Desktop")) { [weak self] in
                guard let self else { return }
                self.editLayout { $0.add(entry, catalog: self.catalog.entries) }
            })
        }
        let folders = layoutStore.layout.items.compactMap { item -> LauncherFolder? in
            if case .folder(let folder) = item { return folder }
            return nil
        }
        let moveMenu = NSMenu()
        for folder in folders {
            moveMenu.addItem(command(folder.title) { [weak self] in
                guard let self else { return }
                self.editLayout { $0.add(entry, catalog: self.catalog.entries, to: folder.id) }
            })
        }
        if !folders.isEmpty {
            let item = NSMenuItem(title: String(localized: "Move to Folder"), action: nil, keyEquivalent: "")
            item.submenu = moveMenu
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let uninstall = command(String(localized: "Uninstall…", comment: "Menu item: open the built-in app uninstaller")) { [weak self] in
            self?.presentUninstall(entry, desktopApp: app)
        }
        uninstall.isEnabled = LauncherUninstall.canTrash(url)
        menu.addItem(uninstall)
        for cleaner in LauncherUninstall.availableCleaners() {
            let item = command(String(localized: "Open in Uninstaller") + " · " + cleaner.name) { [weak self] in
                guard LauncherUninstall.canTrash(url) else { return }
                NSWorkspace.shared.open([url], withApplicationAt: cleaner.url, configuration: NSWorkspace.OpenConfiguration())
                self?.close(didLaunch: true)
            }
            item.isEnabled = LauncherUninstall.canTrash(url)
            menu.addItem(item)
        }
        return menu
    }

    func runningApps(at url: URL) -> [NSRunningApplication] {
        let candidate = url.resolvingSymlinksInPath().standardizedFileURL
        return NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == candidate
        }
    }

    func confirmForceQuit(_ entry: CatalogEntry, running: [NSRunningApplication]) {
        confirm(String(localized: "Force Quit"), detail: entry.name) {
            running.forEach { _ = $0.forceTerminate() }
        }
    }

    func presentUninstall(_ entry: CatalogEntry, desktopApp: LauncherApplication?) {
        guard let url = entry.url, LauncherUninstall.canTrash(url), panel.isVisible else { return }
        modalDepth += 1
        let sheet = UninstallSheetController(
            appURL: url,
            appName: entry.name,
            installedApplications: catalog.entries,
            onComplete: { [weak self] result in
                guard let self else { return }
                if result.removedApplication {
                    if let app = desktopApp {
                        self.editLayout { $0.removeApp(app.id) }
                    } else {
                        let targetPath = url.standardizedFileURL.path
                        self.editLayout { layout in
                            for match in layout.applications where match.path == targetPath {
                                layout.removeApp(match.id)
                            }
                        }
                    }
                    self.catalog.forget(url: url)
                }
                if !result.wasCancelled, !result.failures.isEmpty {
                    let detail = result.failures.map { "\($0.url.lastPathComponent): \($0.reason)" }.joined(separator: "\n")
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Could not move application to Trash")
                    alert.informativeText = detail
                    alert.addButton(withTitle: String(localized: "Show in Finder"))
                    alert.addButton(withTitle: String(localized: "OK"))
                    self.present(alert) { [weak self] response in
                        if response == .alertFirstButtonReturn {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                            self?.close(didLaunch: true)
                        }
                    }
                }
            },
            onDismiss: { [weak self] in
                self?.endModal()
            })
        sheet.present(on: panel)
    }

    func showApplicationInfo(_ entry: CatalogEntry) {
        guard let url = entry.url else { return }
        let bundle = Bundle(url: url)
        let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let architectures = bundle?.executableArchitectures?.map { number in
            switch number.int32Value {
            case 0x0100000c: "Apple Silicon"
            case 0x01000007: "Intel 64-bit"
            default: number.stringValue
            }
        }.joined(separator: ", ") ?? "—"
        Task {
            let bytes = await Task.detached(priority: .utility) { LauncherUninstall.bundleSize(url) }.value
            guard self.panel.isVisible else { return }
            let size = bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
            let detail = [entry.name, String(localized: "Version") + " " + version,
                          architectures, size, entry.bundleID ?? "—", url.path].joined(separator: "\n")
            let alert = NSAlert()
            alert.messageText = String(localized: "Application Information")
            alert.informativeText = detail
            alert.addButton(withTitle: String(localized: "Copy"))
            alert.addButton(withTitle: String(localized: "Close"))
            self.present(alert) { response in
                if response == .alertFirstButtonReturn {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(detail, forType: .string)
                }
            }
        }
    }

    func showMessage(_ title: String, detail: String, parent: NSWindow? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "OK"))
        present(alert, parent: parent) { _ in }
    }

    func confirm(_ title: String, detail: String, parent: NSWindow? = nil, action: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "Confirm")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        present(alert, parent: parent) { if $0 == .alertFirstButtonReturn { action() } }
    }

    func requestName(_ title: String, current: String, action: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        let text = NSTextField(string: current)
        text.frame.size = NSSize(width: 260, height: 24)
        alert.accessoryView = text
        alert.window.initialFirstResponder = text
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        present(alert) { response in
            let name = text.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if response == .alertFirstButtonReturn, !name.isEmpty { action(name) }
        }
    }

    private func sheetOwner(for parent: NSWindow?) -> NSWindow? {
        if let parent, parent.isVisible { return parent }
        if panel.isVisible { return panel }
        return nil
    }

    func present(_ alert: NSAlert, parent: NSWindow? = nil, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let owner = sheetOwner(for: parent) {
            modalDepth += 1
            alert.beginSheetModal(for: owner) { [weak self] response in
                completion(response)
                self?.endModal()
            }
        } else {
            NSApp.activate()
            completion(alert.runModal())
        }
    }

    private func endModal() {
        modalDepth = max(0, modalDepth - 1)
        guard modalDepth == 0, pendingCatalog else { return }
        pendingCatalog = false
        reconcileLayout()
        if panel.isVisible { reload() }
    }

}

extension LauncherPanelController {
    func setCentered(_ centered: Bool) {
        centerPanel = centered
        UserDefaults.standard.set(centered, forKey: "launcherPanelCentered")
        if panel.isVisible { layoutPanel() }
    }

    func removeScanFolder(_ path: String, parent: NSWindow? = nil) {
        editLayout(parent: parent) { $0.extraScanPaths.removeAll { $0 == path } }
    }

    func addScanFolder(parent: NSWindow? = nil) {
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = true
        chooser.canChooseFiles = false
        chooser.allowsMultipleSelection = false
        let owner = sheetOwner(for: parent)
        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            if response == .OK, let url = chooser.url {
                self.editLayout(parent: owner) { layout in
                    let path = url.standardizedFileURL.path
                    if !layout.extraScanPaths.contains(path) { layout.extraScanPaths.append(path) }
                }
            }
        }
        if let owner {
            modalDepth += 1
            chooser.beginSheetModal(for: owner) { [weak self] response in
                handleResponse(response)
                self?.endModal()
            }
        } else {
            NSApp.activate()
            handleResponse(chooser.runModal())
        }
    }

    func exportDesktop(parent: NSWindow? = nil) {
        let chooser = NSSavePanel()
        chooser.allowedContentTypes = [.json]
        chooser.nameFieldStringValue = "launcher-layout.json"
        let owner = sheetOwner(for: parent)
        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = chooser.url else { return }
            do { try Persistence.encode(self.layoutStore.layout).write(to: url, options: .atomic) }
            catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak self] in
                    self?.showMessage(String(localized: "Could not save desktop layout"), detail: message, parent: owner)
                }
            }
        }
        if let owner {
            modalDepth += 1
            chooser.beginSheetModal(for: owner) { [weak self] response in
                handleResponse(response)
                self?.endModal()
            }
        } else {
            NSApp.activate()
            handleResponse(chooser.runModal())
        }
    }

    func importDesktop(parent: NSWindow? = nil) {
        let chooser = NSOpenPanel()
        chooser.allowedContentTypes = [.json]
        chooser.canChooseFiles = true
        chooser.canChooseDirectories = false
        chooser.allowsMultipleSelection = false
        let owner = sheetOwner(for: parent)
        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = chooser.url else { return }
            do {
                let layout = try LauncherLayoutStore.decode(Data(contentsOf: url))
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.confirm(String(localized: "Replace Desktop Layout?"), detail: url.lastPathComponent, parent: owner) {
                        var imported = layout
                        imported.includeInstalledApps(self.catalog.entries)
                        self.folderID = nil
                        self.saveLayout(imported, parent: owner, backingUpCurrent: true)
                        if self.panel.isVisible { self.scrollToTop() }
                    }
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak self] in
                    self?.showMessage(String(localized: "Could not import desktop layout"), detail: message, parent: owner)
                }
            }
        }
        if let owner {
            modalDepth += 1
            chooser.beginSheetModal(for: owner) { [weak self] response in
                handleResponse(response)
                self?.endModal()
            }
        } else {
            NSApp.activate()
            handleResponse(chooser.runModal())
        }
    }

}

private extension LauncherPanelController {
    func managedMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }

    func command(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        LauncherCommandItem(title: title, handler: action)
    }
}

extension LauncherPanelController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) { menuDepth += 1 }
    func menuDidClose(_ menu: NSMenu) {
        menuDepth = max(0, menuDepth - 1)
        if menuDepth == 0 && pendingCatalog {
            pendingCatalog = false
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reconcileLayout()
                if self.panel.isVisible { self.reload() }
            }
        }
    }
}

@MainActor
private final class LauncherCommandItem: NSMenuItem {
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
private final class LauncherCatalogTable: NSTableView {
    var contextMenu: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        return row >= 0 ? contextMenu?(row) : nil
    }
}

@MainActor
private final class LauncherDesktopScrollView: NSScrollView {
    var locksScrolling = false

    override func scrollWheel(with event: NSEvent) {
        if locksScrolling { return }
        super.scrollWheel(with: event)
    }
}

private final class LauncherFilterPill: NSButton {
    var isSelectedPill = false {
        didSet {
            guard isSelectedPill != oldValue else { return }
            needsDisplay = true
            updateAppearance()
        }
    }

    private let pillTitle: String
    private let symbolName: String

    init(title: String, symbolName: String) {
        self.pillTitle = title
        self.symbolName = symbolName
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 12
        refusesFirstResponder = true
        imagePosition = .imageLeading
        imageHugsTitle = true
        font = .systemFont(ofSize: 12, weight: .medium)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 20, height: 24)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let textColor: NSColor = isSelectedPill ? .white : .secondaryLabelColor
        attributedTitle = NSAttributedString(
            string: pillTitle,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: textColor,
            ])
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: pillTitle)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        contentTintColor = textColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isSelectedPill
                ? NSColor.controlAccentColor
                : NSColor.labelColor.withAlphaComponent(0.08)).cgColor
        }
    }
}
