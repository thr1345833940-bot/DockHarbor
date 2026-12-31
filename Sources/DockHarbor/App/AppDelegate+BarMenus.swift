import AppKit
import TrashKit

extension AppDelegate {
    func barContent(_ view: BarContentView, menuFor item: DockItem) -> NSMenu {
        let menu = NSMenu()
        // Left to itself AppKit enables any item whose target answers the selector, which is every
        // item here — the greyed-out states below have to be ours to hold.
        menu.autoenablesItems = false

        switch item.kind {
        case .app(let ref):
            if item.isRunning {
                addWindowSection(to: menu, for: item)
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                menu.addItem(pinToggleItem(for: item))
                menu.addItem(action(
                    String(localized: "Show in Finder", comment: "Menu item: reveal this item in Finder"),
                    item, #selector(revealInFinder(_:))))
                if let recent = recentDocumentsItem(for: item) { menu.addItem(recent) }

                let more = NSMenu()
                more.autoenablesItems = false
                addRenameItems(to: more, for: item)
                if let loginItem = openAtLoginItem(for: item, ref: ref) { more.addItem(loginItem) }
                let forceRelaunch = action(
                    ClickAction.forceRelaunch.title(for: item), item, #selector(forceRelaunchApp(_:)))
                addItem(
                    action(
                        String(localized: "Relaunch", comment: "Menu item: quit this app and open it again"),
                        item, #selector(relaunchApp(_:))),
                    forcedBy: forceRelaunch, for: item, to: more)
                if LauncherUninstall.canTrash(ref.url) {
                    more.addItem(.separator())
                    more.addItem(action(
                        String(localized: "Uninstall…", comment: "Menu item: open the built-in app uninstaller"),
                        item, #selector(uninstallApp(_:))))
                }
                let moreItem = NSMenuItem(
                    title: String(localized: "More", comment: "Submenu holding less-used app actions"),
                    action: nil, keyEquivalent: "")
                moreItem.submenu = more
                menu.addItem(moreItem)

                menu.addItem(.separator())
                addItem(
                    action(
                        item.isHidden
                            ? String(localized: "Show", comment: "Menu item: unhide this app's windows")
                            : String(localized: "Hide", comment: "Menu item: hide this app's windows"),
                        item, #selector(toggleHide(_:))),
                    alternate: action(
                        String(
                            localized: "Hide Others",
                            comment: "Menu item: bring this app forward and hide every other one"),
                        item, #selector(showOnlyApp(_:))),
                    to: menu)
                addItem(
                    action(
                        String(localized: "Quit", comment: "Menu item: quit this app"),
                        item, #selector(quitApp(_:))),
                    forcedBy: action(
                        String(localized: "Force Quit", comment: "Menu item: kill this app without asking it"),
                        item, #selector(forceQuitApp(_:))),
                    for: item, to: menu)
            } else {
                menu.addItem(action(
                    String(localized: "Open", comment: "Menu item: open the disk in Finder"),
                    item, #selector(openItem(_:))))
                menu.addItem(action(
                    String(localized: "Show in Finder", comment: "Menu item: reveal this item in Finder"),
                    item, #selector(revealInFinder(_:))))
                if let recent = recentDocumentsItem(for: item) { menu.addItem(recent) }
                menu.addItem(.separator())
                menu.addItem(pinToggleItem(for: item))
                addRenameItems(to: menu, for: item)
                if let loginItem = openAtLoginItem(for: item, ref: ref) { menu.addItem(loginItem) }
                if LauncherUninstall.canTrash(ref.url) {
                    menu.addItem(.separator())
                    menu.addItem(action(
                        String(localized: "Uninstall…", comment: "Menu item: open the built-in app uninstaller"),
                        item, #selector(uninstallApp(_:))))
                }
            }

        case .window(_, let window):
            let toggle = window.isMinimized
                ? String(localized: "Restore", comment: "Menu item: un-minimise this window")
                : String(localized: "Minimise", comment: "Menu item: minimise this window")
            let minimise = action(toggle, item, #selector(toggleWindowMinimised(_:)))
            menu.addItem(minimise)
            let close = action(
                String(localized: "Close", comment: "Menu item: close this window"),
                item, #selector(closeWindow(_:)))
            // A window on another Space is reached through its entry in the app's Window menu,
            // which is a menu item and has no close button to press.
            close.isEnabled = window.isReachable && !window.isOffSpace
            menu.addItem(close)
            menu.addItem(.separator())
            menu.addItem(pinToggleItem(for: item))
            menu.addItem(action(
                String(localized: "Show in Finder", comment: "Menu item: reveal this item in Finder"),
                item, #selector(revealInFinder(_:))))
            menu.addItem(.separator())
            menu.addItem(action(
                String(localized: "Hide App", comment: "Hide all windows of the app that owns this window"),
                item, #selector(toggleHide(_:))))
            let name = appName(for: item)
            addItem(
                action(
                    String(localized: "Quit \(name)", comment: "Menu item: quit the named app"),
                    item, #selector(quitApp(_:))),
                forcedBy: action(
                    String(localized: "Force Quit \(name)", comment: "Menu item: kill the named app without asking it"),
                    item, #selector(forceQuitApp(_:))),
                for: item, to: menu)

        case .folder(let url):
            let stack = NSMenuItem(
                title: String(localized: "Contents", comment: "Submenu listing what is inside a pinned folder"),
                action: nil, keyEquivalent: "")
            stack.submenu = stacks.menu(for: url, sort: item.stackSort)
            menu.addItem(stack)
            menu.addItem(stackSortItem(for: item))
            menu.addItem(action(
                String(localized: "Show in Finder", comment: "Menu item: reveal this item in Finder"),
                item, #selector(revealInFinder(_:))))
            addRenameItems(to: menu, for: item)
            // A disk pinned as a folder stands in for the disk's own cell, so it carries its Eject.
            if let volume = volumes.volume(at: url) {
                menu.addItem(.separator())
                menu.addItem(ejectItem(for: volume, item: item))
            }
            menu.addItem(.separator())
            menu.addItem(addSeparatorItem(before: item))
            menu.addItem(action(
                String(localized: "Remove from Bar", comment: "Menu item: unpin this item"),
                item, #selector(togglePin(_:))))

        case .file:
            menu.addItem(action(
                String(localized: "Show in Finder", comment: "Menu item: reveal this item in Finder"),
                item, #selector(revealInFinder(_:))))
            addRenameItems(to: menu, for: item)
            menu.addItem(.separator())
            menu.addItem(addSeparatorItem(before: item))
            menu.addItem(action(
                String(localized: "Remove from Bar", comment: "Menu item: unpin this item"),
                item, #selector(togglePin(_:))))

        case .volume(let volume):
            menu.addItem(action(
                String(localized: "Open", comment: "Menu item: open the disk in Finder"),
                item, #selector(openItem(_:))))
            menu.addItem(action(
                String(localized: "Show in Finder", comment: "Menu item: reveal this item in Finder"),
                item, #selector(revealInFinder(_:))))
            menu.addItem(.separator())
            menu.addItem(ejectItem(for: volume, item: item))
            menu.addItem(.separator())
            let hide = NSMenuItem(
                title: String(localized: "Hide Disks", comment: "Menu item: stop showing mounted disks on the bar"),
                action: #selector(hideVolumes), keyEquivalent: "")
            hide.target = self
            menu.addItem(hide)

        case .separator:
            // The divider between the pin group and the tasks is ours, not the user's; it has no
            // stored counterpart to remove.
            guard !item.isImplicitSeparator else { break }
            menu.addItem(action(
                String(localized: "Remove Separator", comment: "Menu item: delete a separator from the bar"),
                item, #selector(togglePin(_:))))

        case .appsMenu:
            for source in AppsMenuSource.allCases {
                let entry = NSMenuItem(
                    title: String(
                        localized: "Show \(source.title)",
                        comment: "Menu item: switch the Apps Menu to the named source, e.g. 'Show All Apps'"),
                    action: #selector(selectAppsMenuSource(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = source.rawValue
                entry.state = settings.appsMenuSource == source ? .on : .off
                menu.addItem(entry)
            }
            menu.addItem(.separator())
            let hide = NSMenuItem(
                title: String(localized: "Hide Apps Menu", comment: "Menu item: take the launcher cell off the bar"),
                action: #selector(hideAppsMenu), keyEquivalent: "")
            hide.target = self
            // Hiding this while the menu-bar icon is gone would take the last route to Settings.
            hide.isEnabled = settings.showStatusItem
            hide.toolTip = settings.showStatusItem
                ? nil
                : String(
                    localized: "Show the menu bar icon first — this menu is the only way back to Settings.",
                    comment: "Why Hide Apps Menu is greyed out")
            menu.addItem(hide)

        case .clock:
            for style in ClockStyle.allCases {
                let entry = NSMenuItem(
                    title: style.title, action: #selector(selectClockStyle(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = style.rawValue
                entry.state = settings.clockStyle == style ? .on : .off
                menu.addItem(entry)
            }
            menu.addItem(.separator())
            menu.addItem(action(
                String(localized: "Open Calendar", comment: "Menu item: open the Calendar app"),
                item, #selector(openCalendarItem(_:))))
            let hideClock = NSMenuItem(
                title: String(localized: "Hide Clock", comment: "Menu item: take the clock off the bar"),
                action: #selector(hideClock), keyEquivalent: "")
            hideClock.target = self
            menu.addItem(hideClock)

        case .trash(let isEmpty):
            menu.addItem(action(
                String(localized: "Open Trash", comment: "Menu item: open the Trash in Finder"),
                item, #selector(openTrash(_:))))
            let empty = action(
                String(localized: "Empty Trash…", comment: "Menu item: empty the Trash, asks first"),
                item, #selector(emptyTrash(_:)))
            empty.isEnabled = !isEmpty && !isEmptyingTrash && !trashAlerts.isPresented
            menu.addItem(empty)
            if let count = item.badge, count > 0 {
                // Pluralised in Localizable.stringsdict — see TrashPrompt for why the rule cannot
                // live in Swift.
                let note = NSMenuItem(
                    title: String(
                        localized: "\(count) items",
                        comment: "How many things are in the Trash, shown greyed out under its menu"),
                    action: nil, keyEquivalent: "")
                note.isEnabled = false
                menu.addItem(.separator())
                menu.addItem(note)
            }

        case .overflow:
            break
        }

        return menu
    }

    /// Verb-based pin toggle ("Pin to Bar" / "Remove from Bar") so menus stay flush-left without
    /// a checkmark gutter.
    private func pinToggleItem(for item: DockItem) -> NSMenuItem {
        let title = model.isPinned(item)
            ? String(localized: "Remove from Bar", comment: "Menu item: unpin this item")
            : String(localized: "Pin to Bar", comment: "Menu item: pin this app so it stays when it quits")
        return action(title, item, #selector(togglePin(_:)))
    }

    /// Window list, or the single affordance that leads to granting Accessibility.
    private func addWindowSection(to menu: NSMenu, for item: DockItem) {
        guard item.pid != nil else { return }

        guard windows.isTrusted else {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let grant = NSMenuItem(
                title: String(
                    localized: "Enable Window List…",
                    comment: "Menu item: ask for the Accessibility permission the window list needs"),
                action: #selector(requestAccessibility(_:)), keyEquivalent: "")
            grant.target = self
            grant.toolTip = String(
                localized: "Listing an app's windows needs Accessibility access.",
                comment: "Tooltip on the Enable Window List menu item")
            menu.addItem(grant)
            return
        }

        let list = windowChoices(for: item)
        guard !list.isEmpty else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        addWindowChoices(to: menu, references: list, toggles: false)
    }

    func windowChoices(for item: DockItem) -> [WindowRef] {
        guard let pid = item.pid else { return [] }
        let current = windowInfo.windows(for: pid)
        if item.groupedWindows.isEmpty { return current }
        return item.groupedWindows.compactMap { old in
            if let live = current.first(where: { $0.id == old.id }) { return live }
            if !old.isReachable, model.items.contains(where: { $0.id == old.id }) { return old }
            return nil
        }
    }

    func addWindowChoices(to menu: NSMenu, references: [WindowRef], toggles: Bool) {
        for window in references {
            var title = window.displayTitle
            if window.isFullScreen {
                title = String(localized: "\(title) (Full Screen)",
                    comment: "Window menu entry for a window that has a Space to itself")
            }
            let entry = NSMenuItem(title: title, action: #selector(raiseWindow(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = WindowChoice(reference: window, toggles: toggles)
            entry.isEnabled = window.isReachable
            entry.state = window.isFocused ? .on : .off
            entry.indentationLevel = window.isMinimized ? 1 : 0
            if window.isMinimized {
                entry.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
            }
            menu.addItem(entry)
        }
    }

    /// The app's recent documents, or nil when it has none we can read.
    ///
    /// From the lists macOS keeps for the Dock when the setting asks and Full Disk Access allows —
    /// those have every app, running or not. Names only: an icon set on the item was not drawn in
    /// this menu on macOS 27, and the folder on hover says what an icon would. Otherwise from the
    /// app's own *Open Recent* menu, which needs it running and Accessibility. See §5.30.
    private func recentDocumentsItem(for item: DockItem) -> NSMenuItem? {
        guard case .app(let ref) = item.kind else { return nil }
        let submenu = NSMenu()
        if settings.recentDocumentLists,
           let urls = RecentDocumentLists.documents(forBundleID: ref.bundleID), !urls.isEmpty {
            for url in urls {
                let entry = NSMenuItem(
                    title: FileManager.default.displayName(atPath: url.path),
                    action: #selector(openRecentFile(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = RecentFile(url: url, app: ref.url)
                entry.toolTip = url.deletingLastPathComponent().path
                submenu.addItem(entry)
            }
        } else if let pid = item.pid {
            for document in recentDocuments.documents(for: pid) {
                let entry = NSMenuItem(
                    title: document.title, action: #selector(openRecentDocument(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = RecentChoice(pid: pid, document: document)
                submenu.addItem(entry)
            }
        }
        guard !submenu.items.isEmpty else { return nil }
        let recent = NSMenuItem(
            title: String(localized: "Open Recent", comment: "Submenu listing the documents this app opened recently"),
            action: nil, keyEquivalent: "")
        recent.submenu = submenu
        return recent
    }

    @objc private func openRecentDocument(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? RecentChoice else { return }
        recentDocuments.open(choice.document, pid: choice.pid)
    }

    /// Opened with the app whose menu it was picked from, not whatever owns the file type — a
    /// Markdown file in VS Code's list goes back to VS Code.
    @objc private func openRecentFile(_ sender: NSMenuItem) {
        guard let file = sender.representedObject as? RecentFile else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([file.url], withApplicationAt: file.app, configuration: configuration)
    }

    final class RecentChoice: NSObject {
        let pid: pid_t
        let document: RecentDocumentsService.Document
        init(pid: pid_t, document: RecentDocumentsService.Document) { self.pid = pid; self.document = document }
    }

    final class RecentFile: NSObject {
        let url: URL
        let app: URL
        init(url: URL, app: URL) { self.url = url; self.app = app }
    }

    final class WindowChoice: NSObject {
        let reference: WindowRef
        let toggles: Bool
        init(reference: WindowRef, toggles: Bool) {
            self.reference = reference
            self.toggles = toggles
        }
    }

    final class GroupMenuChoice: NSObject {
        let item: DockItem
        init(_ item: DockItem) { self.item = item }
    }

    @objc private func requestAccessibility(_ sender: NSMenuItem) {
        windows.requestTrust()
        // The prompt only ever appears once per app; send repeat askers straight to the settings pane.
        if !windows.isTrusted { windows.openAccessibilitySettings() }
    }

    @objc private func raiseWindow(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? WindowChoice else { return }
        if choice.toggles { _ = windows.toggleWindow(choice.reference) }
        else { _ = windows.raiseWindow(choice.reference) }
        windowInfo.scheduleRefresh(pid: choice.reference.pid)
    }

    /// Rename, and — only once there is one to undo — the way back to the real name.
    ///
    /// Not offered on a window button: the name belongs to the app, and that cell is showing a
    /// window title. Right-clicking one and renaming "the app" from there would be a menu item that
    /// changes something the user is not looking at.
    /// The menu for the empty run beside the cells: the bar itself, rather than anything on it.
    func barContent(_ view: BarContentView, menuForBackgroundAt index: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(addSeparatorItem(atVisualIndex: modelIndex(of: index, on: view)))

        let autohide = NSMenuItem(
            title: String(
                localized: "Auto-hide the Bar",
                comment: "Menu item: let the bar slide away until the pointer reaches the edge"),
            action: #selector(toggleAutohide), keyEquivalent: "")
        autohide.target = self
        autohide.state = settings.autohide ? .on : .off
        menu.addItem(autohide)

        menu.addItem(.separator())
        let about = NSMenuItem(
            title: String(localized: "About DockHarbor", comment: "Menu item: open the About window"),
            action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)

        let quit = NSMenuItem(
            title: String(localized: "Quit DockHarbor", comment: "Menu item: quit this app"),
            action: #selector(quitDockHarbor), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    @objc private func showAbout() {
        AboutPanel.show()
    }

    @objc private func toggleAutohide() {
        var updated = settings
        updated.autohide.toggle()
        if !updated.autohide { updated.revealHotKeyEnabled = false }
        apply(updated)
    }

    @objc private func quitDockHarbor() {
        NSApp.terminate(nil)
    }

    /// *Open at Login*, ticked when the app already does — or nil when this macOS no longer has the
    /// list, or the app is DockHarbor, whose own launch at login is in Settings and works differently.
    private func openAtLoginItem(for item: DockItem, ref: AppRef) -> NSMenuItem? {
        guard AppLoginItems.isAvailable, ref.bundleID != Bundle.main.bundleIdentifier else { return nil }
        return action(
            String(localized: "Open at Login", comment: "Menu item: open this app when you log in"),
            item, #selector(toggleOpenAtLogin(_:)),
            state: AppLoginItems.isEnabled(url: ref.url, bundleID: ref.bundleID))
    }

    @objc private func toggleOpenAtLogin(_ sender: NSMenuItem) {
        guard let item = item(from: sender), case .app(let ref) = item.kind else { return }
        let enable = sender.state != .on
        if !AppLoginItems.setEnabled(enable, url: ref.url, bundleID: ref.bundleID) {
            NSLog("DockHarbor: could not \(enable ? "add" : "remove") \(ref.name) as a login item")
            NSSound.beep()
        }
    }

    /// *Sort By*, with the folder's current order ticked — as the Dock offers it on a stack.
    private func stackSortItem(for item: DockItem) -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for sort in StackSort.allCases {
            let choice = action(sort.title, item, #selector(selectStackSort(_:)), state: sort == item.stackSort)
            // The item's id is already the represented object, so the order rides on the tag.
            choice.tag = StackSort.allCases.firstIndex(of: sort) ?? 0
            submenu.addItem(choice)
        }
        let menuItem = NSMenuItem(
            title: String(localized: "Sort By", comment: "Submenu choosing the order a folder stack lists its contents in"),
            action: nil, keyEquivalent: "")
        menuItem.submenu = submenu
        return menuItem
    }

    @objc private func selectStackSort(_ sender: NSMenuItem) {
        guard let item = item(from: sender),
              StackSort.allCases.indices.contains(sender.tag) else { return }
        model.setStackSort(item, to: StackSort.allCases[sender.tag])
    }

    private func addRenameItems(to menu: NSMenu, for item: DockItem) {
        menu.addItem(action(
            String(localized: "Rename…", comment: "Menu item: give this item a name of your own"),
            item, #selector(renameItem(_:))))
        guard model.customName(of: item) != nil else { return }
        menu.addItem(action(
            String(localized: "Reset Name", comment: "Menu item: drop a custom name and use the real one"),
            item, #selector(resetItemName(_:))))
    }

    @objc private func renameItem(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        guard let name = askForName(current: model.customName(of: item), placeholder: item.displayName)
        else { return }
        model.rename(item, to: name)
    }

    @objc private func resetItemName(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        model.rename(item, to: nil)
    }

    /// Nil when the user cancels; an empty string is a real answer meaning "use the real name".
    private func askForName(current: String?, placeholder: String) -> String? {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = String(
            localized: "Rename “\(placeholder)”",
            comment: "Rename dialog title; the placeholder is the item's current name")
        alert.informativeText = String(
            localized: """
                This changes the label on the bar and in the hover title. \
                Leave it empty to go back to the real name.
                """,
            comment: "Rename dialog body")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = current ?? ""
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: String(
            localized: "Rename", comment: "Button that confirms the rename dialog"))
        alert.addButton(withTitle: String(
            localized: "Cancel", comment: "Button that dismisses a confirmation without acting"))
        // Otherwise the sheet opens with the buttons focused and the first keystroke is a shortcut.
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    /// `primary`, with `alternate` in its place while ⌥ is held — the system Dock's way of keeping
    /// the stronger form of an action one key away without making the menu any longer.
    private func addItem(_ primary: NSMenuItem, alternate: NSMenuItem, to menu: NSMenu) {
        menu.addItem(primary)
        alternate.keyEquivalentModifierMask = .option
        alternate.isAlternate = true
        menu.addItem(alternate)
    }

    /// A polite action with its forced form behind ⌥ — or, for an app that has stopped answering,
    /// the forced form alone. The polite one is a request such an app never hears, and the moment
    /// you are looking for the forced one is the moment you are least likely to remember the key
    /// that shows it. The system Dock swaps Force Quit in for the same reason.
    private func addItem(
        _ polite: NSMenuItem, forcedBy forced: NSMenuItem, for item: DockItem, to menu: NSMenu
    ) {
        if item.isUnresponsive {
            menu.addItem(forced)
        } else {
            addItem(polite, alternate: forced, to: menu)
        }
    }

    func action(
        _ title: String,
        _ item: DockItem,
        _ selector: Selector,
        state: Bool? = nil
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        menuItem.target = self
        menuItem.representedObject = item.groupedWindows.isEmpty ? item.id as Any : GroupMenuChoice(item)
        if let state { menuItem.state = state ? .on : .off }
        return menuItem
    }

    /// "Add Separator" for the cell the user pointed at, which is the only thing that gives a
    /// divider a position: it goes on that cell's leading side, the same slot a drop there lands in.
    private func addSeparatorItem(before item: DockItem) -> NSMenuItem {
        let menuItem = action(
            String(localized: "Add Separator", comment: "Menu item: put a divider on the bar"),
            item, #selector(addSeparator(_:)))
        greyOutSeparatorItemWhenSorted(menuItem)
        return menuItem
    }

    /// The same command from the background, where the position is a gap rather than a cell.
    private func addSeparatorItem(atVisualIndex index: Int) -> NSMenuItem {
        let menuItem = NSMenuItem(
            title: String(localized: "Add Separator", comment: "Menu item: put a divider on the bar"),
            action: #selector(addSeparatorAtIndex(_:)), keyEquivalent: "")
        menuItem.target = self
        menuItem.representedObject = index
        greyOutSeparatorItemWhenSorted(menuItem)
        return menuItem
    }

    /// A sorted bar drops separators rather than ordering them, so one added now would not appear
    /// until the order is the user's again.
    private func greyOutSeparatorItemWhenSorted(_ menuItem: NSMenuItem) {
        menuItem.isEnabled = settings.sortOrder == .manual
        menuItem.toolTip = settings.sortOrder == .manual
            ? nil
            : String(
                localized: "Separators only show while the order is As Arranged.",
                comment: "Why Add Separator is greyed out")
    }

    @objc private func addSeparator(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        let id = item.groupedWindows.first?.id ?? item.id
        model.addSeparator(atVisualIndex: model.items.firstIndex { $0.id == id })
    }

    @objc private func addSeparatorAtIndex(_ sender: NSMenuItem) {
        guard let index = sender.representedObject as? Int else { return }
        model.addSeparator(atVisualIndex: index)
    }

    func item(from sender: Any?) -> DockItem? {
        let represented = (sender as? NSMenuItem)?.representedObject
        if let choice = represented as? GroupMenuChoice {
            guard case .app(let ref) = choice.item.kind,
                  model.items.contains(where: { candidate in
                      candidate.pid == choice.item.pid && candidate.iconOverrideKey == ref.bundleID
                  }) else { return nil }
            return choice.item
        }
        guard let id = represented as? String else { return nil }
        return (model.items + model.overflowItems).first { $0.id == id }
    }

}
