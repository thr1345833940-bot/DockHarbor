import AppKit
import Combine
import UniformTypeIdentifiers
import TrashKit
import HarborToolboxKit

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
    static let iconSize: CGFloat = 28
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

    let catalog: AppCatalogService
    let recents: RecentAppsService

    let panel = LauncherPanel()
    let searchField = NSSearchField()
    let settingsButton = NSButton()
    let scrollView = LauncherDesktopScrollView()
    let tableView = LauncherCatalogTable()
    let grid = LauncherGridView()
    let tabs = NSSegmentedControl(labels: [String(localized: "Launcher Desktop"), String(localized: "All Apps")],
                                          trackingMode: .selectOne, target: nil, action: nil)
    let filterBar = NSStackView()
    var filterButtons: [(filter: DesktopFilter, button: LauncherFilterPill)] = []
    var filterBarHeight: NSLayoutConstraint?
    var filterBarTop: NSLayoutConstraint?
    let viewOptions = NSButton()
    let folderBackButton = NSButton()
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
    var rememberedSize = NSSize(width: 740, height: 550)
    var persistedSize = NSSize(width: 740, height: 550)
    @Published var centerPanel = false
    @Published private(set) var extraScanPaths: [String] = []
    let footerButton = NSButton()
    let powerBar = NSStackView()
    let power = PowerService()
    /// Collapsed to nothing rather than merely hidden, so the panel loses the height too.
    var powerBarHeight: NSLayoutConstraint?
    private var footerHeight: NSLayoutConstraint?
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
        super.init()
        buildPanel()
        if let toolbox {
            tabs.segmentCount = 3
            tabs.setLabel(String(localized: "Toolbox"), forSegment: 2)
            toolbox.onPinChanged = { [weak self] pinned in
                self?.panel.level = pinned ? .floating : .popUpMenu
            }
            panel.onCancel = { [weak self] in
                guard let self, self.showingToolbox, self.toolbox?.isPresentingModal != true else { return false }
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
        guard showingToolbox, toolbox?.isPresentingModal != true else { return false }
        if !searchFocused {
            panel.makeFirstResponder(searchField)
        } else if !searchField.stringValue.isEmpty {
            searchField.stringValue = ""
            toolbox?.query = ""
        } else if toolbox?.isPinned != true {
            close()
        }
        return true
    }

    func close(didLaunch: Bool = false) {
        guard panel.isVisible else { return }
        persistPanelSizeIfNeeded()
        isTearingDown = true
        toolbox?.setPanelVisible(false)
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
        toolbox?.setPanelVisible(showingToolbox && panel.isVisible)
        if showingToolbox {
            toolbox?.query = searchField.stringValue
            searchField.placeholderString = String(localized: "Search Toolbox")
            viewOptions.isHidden = true
            folderBackButton.isHidden = true
            filterBar.isHidden = true
            filterBarHeight?.constant = 0
            filterBarTop?.constant = 0
            powerBar.isHidden = true
            powerBarHeight?.constant = 0
            footerButton.isHidden = true
            footerHeight?.constant = 0
            scrollView.isHidden = true
            emptyLabel.isHidden = true
            layoutPanel()
            return
        }
        footerButton.isHidden = false
        footerHeight?.constant = Self.footerHeight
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
            savedColumns: showingAllDesktop ? layoutStore.layout.gridColumns : nil)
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
        // Stopping at the ends rather than wrapping: the list is grouped and long, and a jump from
        // Utilities back to Books reads as a glitch.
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

    func height(for row: Row) -> CGFloat {
        switch row {
        case .header: Self.headerHeight
        case .app: Self.rowHeight
        }
    }

    /// Anchored to the inward edge of the launcher button, then clamped into the screen — the same
    /// rule `ItemView.present(_:)` used to get from `NSMenu` for free.
    func layoutPanel() {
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

        let footerHeight = footerButton.heightAnchor.constraint(equalToConstant: Self.footerHeight)
        self.footerHeight = footerHeight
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
            footerHeight,
        ])

        if let toolbox {
            let view = toolbox.makePanelView()
            view.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: scrollView.topAnchor),
                view.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            ])
            view.isHidden = true
            toolboxView = view
        }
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

