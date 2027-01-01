import AppKit
import UniformTypeIdentifiers
import TrashKit

// MARK: - Desktop and management

extension LauncherPanelController {
    enum DesktopArrangeMode {
        case compactPack
        case blocksFirst
        case nameAscending
        case recentApps

        var menuTitle: String {
            switch self {
            case .compactPack: String(localized: "Compact Pack")
            case .blocksFirst: String(localized: "Large Icons & Folders First")
            case .nameAscending: String(localized: "Sort by Name (A–Z)")
            case .recentApps: String(localized: "Sort by Recent Apps")
            }
        }

        var toastMessage: String {
            switch self {
            case .compactPack: String(localized: "Desktop compacted")
            case .blocksFirst: String(localized: "Sorted with large blocks first")
            case .nameAscending: String(localized: "Sorted by name")
            case .recentApps: String(localized: "Sorted by recent usage")
            }
        }
    }

    @objc func tabChanged() {
        let nextPage = Page(rawValue: tabs.selectedSegment) ?? .desktop
        page = nextPage == .toolbox && toolbox == nil ? .desktop : nextPage
        if page == .allApps { listSource = .allApps }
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

    func setGridDensity(_ density: LauncherGridDensity) {
        guard gridDensity != density else { return }
        gridDensity = density
        UserDefaults.standard.set(density.rawValue, forKey: "launcherGridDensity")
        grid.animateNextLayoutChange()
        if panel.isVisible { reload() }
    }

    func setAppLarge(_ appID: UUID, large: Bool) {
        let cols = grid.currentColumns
        grid.animateNextLayoutChange()
        editLayout { layout in
            let base = LauncherGridSolver.resolvePlacements(
                items: layout.items,
                positions: layout.positions,
                savedColumns: layout.gridColumns,
                columns: cols)
            layout.setAppLarge(appID, large: large)
            let solved = LauncherGridSolver.solveResize(
                folderID: appID,
                newSpan: large ? (2, 2) : (1, 1),
                in: base,
                columns: cols)
            layout.applyPlacements(solved, columns: cols)
        }
    }

    func arrangeDesktop(_ mode: DesktopArrangeMode) {
        let snapshot = layoutStore.layout
        let cols = max(1, grid.currentColumns)

        let recentOrder: [String: Int]
        if mode == .recentApps {
            var order: [String: Int] = [:]
            for (index, entry) in recents.entries().enumerated() {
                if let path = entry.url?.standardizedFileURL.path, order[path] == nil {
                    order[path] = index
                }
            }
            recentOrder = order
        } else {
            recentOrder = [:]
        }

        func itemTitle(_ item: LauncherItem) -> String {
            switch item {
            case .app(let app): app.name
            case .folder(let folder): folder.title
            }
        }

        func itemRecency(_ item: LauncherItem) -> Int {
            switch item {
            case .app(let app):
                let path = URL(fileURLWithPath: app.path).standardizedFileURL.path
                return recentOrder[path] ?? Int.max
            case .folder(let folder):
                return folder.apps.map { app in
                    recentOrder[URL(fileURLWithPath: app.path).standardizedFileURL.path] ?? Int.max
                }.min() ?? Int.max
            }
        }

        grid.animateNextLayoutChange()
        editLayout { layout in
            let ordered: [LauncherItem]
            switch mode {
            case .compactPack:
                let base = LauncherGridSolver.resolvePlacements(
                    items: layout.items,
                    positions: layout.positions,
                    savedColumns: layout.gridColumns,
                    columns: cols)
                let rank = Dictionary(uniqueKeysWithValues: base.map { ($0.id, ($0.row, $0.column)) })
                ordered = layout.items.sorted { lhs, rhs in
                    let l = rank[lhs.id] ?? (Int.max, Int.max)
                    let r = rank[rhs.id] ?? (Int.max, Int.max)
                    return l.0 != r.0 ? l.0 < r.0 : l.1 < r.1
                }
            case .blocksFirst:
                ordered = layout.items.enumerated().sorted { lhs, rhs in
                    func bucket(_ item: LauncherItem) -> Int {
                        if item.span.columns > 1 || item.span.rows > 1 { return 0 }
                        if case .folder = item { return 1 }
                        return 2
                    }
                    let lb = bucket(lhs.element)
                    let rb = bucket(rhs.element)
                    return lb != rb ? lb < rb : lhs.offset < rhs.offset
                }.map(\.element)
            case .nameAscending:
                ordered = layout.items.sorted {
                    itemTitle($0).localizedStandardCompare(itemTitle($1)) == .orderedAscending
                }
            case .recentApps:
                ordered = layout.items.enumerated().sorted { lhs, rhs in
                    let lr = itemRecency(lhs.element)
                    let rr = itemRecency(rhs.element)
                    return lr != rr ? lr < rr : lhs.offset < rhs.offset
                }.map(\.element)
            }
            layout.items = ordered
            let packed = LauncherGridLayout.place(ordered, columns: cols)
            layout.applyPlacements(packed, columns: cols)
        }

        let arranged = layoutStore.layout
        guard arranged != snapshot else { return }
        undoToast.show(message: mode.toastMessage) { [weak self] in
            guard let self, self.layoutStore.layout == arranged else { return }
            self.grid.animateNextLayoutChange()
            self.saveLayout(snapshot)
        }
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

extension LauncherPanelController {
    @objc func showOptions() {
        let menu = managedMenu()

        if showingToolbox {
            menu.addItem(command(String(localized: "Manage Built-in Tools…")) { [weak self] in
                self?.toolbox?.isShowingCatalog = true
            })
            let editTitle = toolbox?.isEditingWall == true
                ? String(localized: "Done Editing Layout")
                : String(localized: "Edit Tile Layout")
            menu.addItem(command(editTitle) { [weak self] in
                self?.toolbox?.isEditingWall.toggle()
            })
            menu.addItem(.separator())
            menu.addItem(command(String(localized: "Add CLI Tool")) { [weak self] in
                self?.toolbox?.presentNewCLITool()
            })
            menu.addItem(command(String(localized: "Open Tool Configuration Folder")) { [weak self] in
                self?.toolbox?.openConfigurationFolder()
                self?.close(didLaunch: true)
            })
        } else {
            if showingDesktop {
                let densityMenu = NSMenu()
                for density in LauncherGridDensity.allCases {
                    let item = command(density.label) { [weak self] in
                        self?.setGridDensity(density)
                    }
                    item.state = density == gridDensity ? .on : .off
                    densityMenu.addItem(item)
                }
                let densityItem = NSMenuItem(title: String(localized: "Grid Density"), action: nil, keyEquivalent: "")
                densityItem.submenu = densityMenu
                menu.addItem(densityItem)

                let arrangeMenu = NSMenu()
                let modes: [DesktopArrangeMode] = [.compactPack, .blocksFirst, .nameAscending, .recentApps]
                for mode in modes {
                    arrangeMenu.addItem(command(mode.menuTitle) { [weak self] in
                        self?.arrangeDesktop(mode)
                    })
                }
                let arrangeItem = NSMenuItem(title: String(localized: "Auto-Arrange Desktop"), action: nil, keyEquivalent: "")
                arrangeItem.submenu = arrangeMenu
                menu.addItem(arrangeItem)

                menu.addItem(command(String(localized: "New Folder")) { [weak self] in self?.newFolder() })
                menu.addItem(.separator())
            }

            menu.addItem(command(String(localized: "Add Application Scan Folder")) { [weak self] in self?.addScanFolder() })
            for path in layoutStore.layout.extraScanPaths {
                menu.addItem(command(String(localized: "Remove Scan Folder") + " · " + URL(fileURLWithPath: path).lastPathComponent) { [weak self] in
                    self?.removeScanFolder(path)
                })
            }
            if showingDesktop {
                menu.addItem(command(String(localized: "Export Desktop Layout")) { [weak self] in self?.exportDesktop() })
                menu.addItem(command(String(localized: "Import Desktop Layout")) { [weak self] in self?.importDesktop() })
            }
            let center = command(String(localized: "Center Launcher")) { [weak self] in
                guard let self else { return }
                self.setCentered(!self.centerPanel)
            }
            center.state = centerPanel ? .on : .off
            menu.addItem(center)
        }

        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let settingsItem = command(String(localized: "Settings…")) { [weak self] in
            self?.showSettings()
        }
        settingsItem.keyEquivalent = ","
        settingsItem.keyEquivalentModifierMask = .command
        menu.addItem(settingsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: viewOptions.bounds.height + 4), in: viewOptions)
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
            let isInFolder = layoutStore.layout.items.contains { item in
                if case .folder(let folder) = item { return folder.apps.contains(where: { $0.id == app.id }) }
                return false
            }
            if isInFolder {
                menu.addItem(command(String(localized: "Move to Desktop")) { [weak self] in
                    self?.editLayout { $0.moveApp(app, to: nil) }
                })
            } else if showingDesktop && desktopFilter == .all {
                let isCurrentlyLarge = app.isLarge == true
                let title = isCurrentlyLarge
                    ? String(localized: "Standard Icon Size (1×1)")
                    : String(localized: "Enlarge Icon (2×2)")
                menu.addItem(command(title) { [weak self] in
                    self?.setAppLarge(app.id, large: !isCurrentlyLarge)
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

    func commitConfirmedDesktopImport(_ layout: LauncherLayout, parent: NSWindow? = nil) {
        var imported = layout
        imported.includeInstalledApps(catalog.entries)
        folderID = nil
        saveLayout(imported, parent: parent, backingUpCurrent: true)
        if panel.isVisible { scrollToTop() }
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
                        self.commitConfirmedDesktopImport(layout, parent: owner)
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

extension LauncherPanelController {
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
