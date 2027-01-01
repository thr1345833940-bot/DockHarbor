import AppKit
import TrashKit

// MARK: - Bar interaction

extension AppDelegate: BarContentViewDelegate {
    func barContent(_ view: BarContentView, perform action: ClickAction, on item: DockItem) {
        switch action {
        case .activate: model.press(item)
        case .revealInFinder: model.revealInFinder(item)
        case .toggleHide: model.hide(item)
        case .showOnly: model.showOnly(item)
        case .quit: model.quit(item)
        case .forceRelaunch: model.forceRelaunch(item)
        case .closeWindow: model.close(item)
        }
    }

    func barContent(_ view: BarContentView, stackMenuFor item: DockItem) -> NSMenu? {
        if item.opensGroupedWindowMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.minimumWidth = 180
            addWindowChoices(to: menu, references: windowChoices(for: item), toggles: true)
            // A stale app count has no targets; do not fall through to cycling an arbitrary window.
            return menu
        }
        guard case .folder(let url) = item.kind else { return nil }
        return stacks.menu(for: url, sort: item.stackSort)
    }

    func barContent(
        _ view: BarContentView, showHiddenAppsAt anchor: NSRect, onDismiss: @escaping () -> Void
    ) -> Bool {
        hiddenApps.onActivate = { [weak self] item in
            guard let self, let current = self.currentHiddenItem(item) else { return }
            self.model.bringHiddenAppForward(current)
        }
        hiddenApps.onShowAll = { [weak self] in
            guard let self else { return }
            for hidden in self.model.overflowItems {
                self.model.bringHiddenAppForward(hidden)
            }
        }
        hiddenApps.onQuit = { [weak self] item in
            guard let self, let current = self.currentHiddenItem(item) else { return }
            self.model.quit(current)
        }
        hiddenApps.onForceQuit = { [weak self] item in
            guard let self, let current = self.currentHiddenItem(item) else { return }
            self.model.forceQuit(current)
        }
        return hiddenApps.toggle(
            items: model.overflowItems,
            anchor: anchor,
            edge: coordinator.edge(for: view.window),
            screen: view.window?.screen,
            barFrame: coordinator.launcherBarFrame(for: view.window),
            appearance: settings.appearance.nsAppearance,
            onDismiss: onDismiss)
    }

    private func currentHiddenItem(_ item: DockItem) -> DockItem? {
        model.overflowItems.first { $0.id == item.id && $0.pid == item.pid && $0.launchDate == item.launchDate }
    }

    func barContent(
        _ view: BarContentView, showLauncherAt anchor: NSRect, onDismiss: @escaping () -> Void
    ) -> Bool {
        launcher.toggle(
            anchor: anchor, edge: coordinator.edge(for: view.window), screen: view.window?.screen,
            barFrame: coordinator.launcherBarFrame(for: view.window), returningTo: coordinator.keyboardReturnApp, onDismiss: onDismiss)
    }

    func barContent(_ view: BarContentView, didMove item: DockItem, toVisualIndex index: Int) {
        if item.isTrash || item.isOverflow {
            let modelIndex = modelIndex(of: index, on: view)
            guard let updated = settings.reorderingTrailingItem(item, to: modelIndex, in: model.items),
                  updated != settings else { return }
            apply(updated)
            return
        }
        // Arranging something by hand is a statement that you want it arranged by hand. Without
        // this the drop would be saved to disk and then immediately sorted away, which looks like
        // the bar refusing to move.
        BarReorder.moveOrdinary(
            sortOrder: settings.sortOrder,
            applyManual: {
                var updated = settings
                updated.sortOrder = .manual
                apply(updated)
            },
            move: {
                model.move(item, toVisualIndex: modelIndex(of: index, on: view))
            })
    }

    func barContent(_ view: BarContentView, didDropFiles urls: [URL], on item: DockItem) {
        model.open(urls, with: item)
    }

    func barContent(
        _ view: BarContentView, didDropFiles urls: [URL], into folder: URL, operation: FolderDrop.Operation
    ) {
        Task {
            let failures = await FileMover.file(urls, into: folder, operation: operation)
            guard !failures.isEmpty else { return }
            // A move that did not happen is worth more than a beep: the file is not where the user
            // let go of it, and only this can say where it still is and why.
            NSApp.activate()
            let alert = NSAlert()
            let name = FileManager.default.displayName(atPath: folder.path)
            alert.messageText = operation == .move
                ? String(
                    localized: "Not everything could be moved to “\(name)”.",
                    comment: "Alert title after a drop on a pinned folder failed for some files; the folder's name")
                : String(
                    localized: "Not everything could be copied to “\(name)”.",
                    comment: "Alert title after a drop on a pinned folder failed for some files; the folder's name")
            alert.informativeText = failures.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
            alert.runModal()
        }
    }

    func barContent(_ view: BarContentView, eject volumes: [MountedVolume]) {
        eject(volumes)
    }

    func barContent(_ view: BarContentView, stepWindowsOf item: DockItem, by step: Int) {
        guard settings.scrollStepsWindows else { return }
        model.stepWindows(item, by: step)
    }

    func barContent(_ view: BarContentView, springOpen item: DockItem) {
        model.springOpen(item)
    }

    func barContent(_ view: BarContentView, didDropFiles urls: [URL], atVisualIndex index: Int) {
        var offset = 0
        let start = modelIndex(of: index, on: view)
        for url in urls where model.pin(url: url, atVisualIndex: start + offset) {
            offset += 1
        }
    }

    /// Translates a drop position on one bar into a position in the model's strip.
    ///
    /// They are the same list in every mode but `ScreenMode.perDisplay`, where a bar shows only the
    /// tasks whose windows are on its display and so numbers its cells differently to the model.
    /// Dropping before a cell means dropping before that same cell in the strip; past the last one
    /// means the end, which is where the unfiltered trailing group already is.
    func modelIndex(of index: Int, on view: BarContentView) -> Int {
        BarReorder.index(index, visible: view.items, all: model.items)
    }

    /// The window a cell stands for: the one it *is* for a window button, or the app's focused
    /// window for an app — the one the user would name if asked what the app is showing, which is
    /// the same window the hover title already describes.
    func barContent(_ view: BarContentView, previewFor item: DockItem) async -> NSImage? {
        guard settings.windowPreviews else { return nil }
        guard let reference = previewTarget(for: item) else { return nil }
        return await previews.preview(for: reference)
    }

    private func previewTarget(for item: DockItem) -> WindowRef? {
        if let window = item.windowReference { return window }
        guard let pid = item.pid else { return nil }
        let windows = item.groupedWindows.isEmpty ? windowInfo.windows(for: pid) : windowChoices(for: item)
        // Unreachable stand-ins name a window we hold nothing for; there is nothing to capture.
        return (windows.first(where: \.isFocused) ?? windows.first).flatMap {
            $0.isReachable ? $0 : nil
        }
    }

    func barContent(_ view: BarContentView, didDragOutOfBar item: DockItem, at screenPoint: NSPoint) {
        _ = screenPoint
        guard item.isPinned else { return }
        model.unpin(item)
    }

}

enum BarReorder {
    static func index(_ index: Int, visible: [DockItem], all: [DockItem]) -> Int {
        guard index < visible.count else { return all.count }
        let item = visible[index]
        let id = item.groupedWindows.first?.id ?? item.id
        return all.firstIndex { $0.id == id } ?? all.count
    }

    static func moveOrdinary(
        sortOrder: SortOrder, applyManual: () -> Void, move: () -> Void
    ) {
        if sortOrder != .manual {
            applyManual()
        }
        move()
    }
}
