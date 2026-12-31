import AppKit

extension BarContentView {
    // MARK: - Dragging destination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let point = convert(sender.draggingLocation, from: nil)

        if sender.draggingPasteboard.availableType(from: [.dockharborItem]) != nil {
            // Rearranging the bar is not carrying something somewhere; nothing should open.
            cancelSpringLoad()
            // A disk's own cell carried to the Trash, which is how the Dock ejects one.
            if let target = itemView(at: point), target.item.isTrash, draggedVolume(sender) != nil {
                setCaret(nil)
                setDropTarget(target, ejects: true)
                return .move
            }
            setDropTarget(nil)
            let rawIndex = insertionIndex(at: point)
            setCaret(clampedInsertionIndex(rawIndex, forDragged: draggedItem(sender)))
            return .move
        }

        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else {
            cancelSpringLoad()
            return []
        }
        updateSpringLoad(over: itemView(at: point))

        if let target = itemView(at: point),
           let action = dropAction(for: urls, on: target.item, mask: sender.draggingSourceOperationMask) {
            setCaret(nil)
            if case .eject = action {
                setDropTarget(target, ejects: true)
            } else {
                setDropTarget(action == .refused ? nil : target)
            }
            switch action {
            case .refused: return []
            case .trash: return .delete
            // Not `.delete`, which tells the source the items went in the Trash: a disk does not.
            case .eject: return .generic
            case .openWith: return .generic
            // The cursor says which, as Finder's does: a plus for a copy, nothing for a move.
            case .file(_, .copy): return .copy
            case .file(_, .move): return .move
            }
        }

        setDropTarget(nil)
        setCaret(insertionIndex(at: point))
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        cancelSpringLoad()
        setCaret(nil)
        setDropTarget(nil)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        defer {
            cancelSpringLoad()
            setCaret(nil)
            setDropTarget(nil)
        }

        if let id = sender.draggingPasteboard.string(forType: .dockharborItem),
           let item = items.first(where: { $0.id == id }) {
            if let target = itemView(at: point), target.item.isTrash, let volume = item.volume {
                delegate?.barContent(self, eject: [volume])
            } else {
                let targetIndex = clampedInsertionIndex(insertionIndex(at: point), forDragged: item)
                delegate?.barContent(self, didMove: item, toVisualIndex: targetIndex)
            }
            return true
        }

        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return false }

        if let target = itemView(at: point),
           let action = dropAction(for: urls, on: target.item, mask: sender.draggingSourceOperationMask) {
            switch action {
            case .refused:
                return false
            case .file(let folder, let operation):
                delegate?.barContent(self, didDropFiles: urls, into: folder, operation: operation)
            case .openWith, .trash:
                delegate?.barContent(self, didDropFiles: urls, on: target.item)
            case .eject(let volumes):
                delegate?.barContent(self, eject: volumes)
            }
            return true
        }

        delegate?.barContent(self, didDropFiles: urls, atVisualIndex: insertionIndex(at: point))
        return true
    }

    /// A drag that is let go of without being dropped here — or cancelled with Escape — ends
    /// without `draggingExited` when the pointer is still over the bar.
    override func draggingEnded(_ sender: NSDraggingInfo) {
        cancelSpringLoad()
    }

    /// Starts the spring-loading delay when a file drag arrives on a cell that opens, and
    /// abandons it when the drag moves off — see `SpringLoad`.
    private func updateSpringLoad(over view: ItemView?) {
        let id = view.flatMap { $0.item.springsOpen ? $0.item.id : nil }
        let previous = springLoad.target
        let arm = springLoad.hover(id)
        if springLoad.target != previous {
            springTimer?.invalidate()
            springTimer = nil
        }
        guard arm, let id, let delay = SpringLoad.delay() else { return }

        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.spring(id) }
        }
        RunLoop.main.add(timer, forMode: .common)
        springTimer = timer
    }

    private func spring(_ id: String) {
        springTimer = nil
        guard springLoad.fire(id), let item = items.first(where: { $0.id == id }) else { return }
        delegate?.barContent(self, springOpen: item)
    }

    private func cancelSpringLoad() {
        springTimer?.invalidate()
        springTimer = nil
        springLoad.reset()
    }

    private enum DropAction: Equatable {
        case openWith, trash
        case eject([MountedVolume])
        case file(URL, FolderDrop.Operation)
        /// The cell is the target, and there is nothing to do: a file onto the folder it is already
        /// in, or a folder onto itself. Finder shows no operation for those, and neither does this.
        case refused
    }

    /// Dropping on the Trash always trashes. Dropping on an app opens the files with it — except
    /// when the payload is itself an application, where "open an app with an app" is meaningless
    /// and the user plainly meant to pin it. Dropping on a folder moves or copies the files into it,
    /// as Finder would; an application goes in too, since a folder is where one is installed.
    ///
    /// Disks dropped on the Trash eject instead, as in the Dock — all of them, or none: a drop that
    /// mixes a disk with files is refused, as is the startup disk, which cannot go either way. A
    /// disk's cell takes files as a folder does, unless it is read-only.
    private func dropAction(for urls: [URL], on item: DockItem, mask: NSDragOperation) -> DropAction? {
        if item.isTrash {
            if let volumes = MountedVolume.ejectsOnTrash(urls, volume: MountedVolume.init(url:)) {
                return .eject(volumes)
            }
            let isVolume = { (url: URL) in
                (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
            }
            return urls.contains(where: isVolume) ? .refused : .trash
        }
        if case .folder(let url) = item.kind { return folderDrop(of: urls, into: url, mask: mask) }
        if case .volume(let volume) = item.kind {
            return volume.isReadOnly ? .refused : folderDrop(of: urls, into: volume.url, mask: mask)
        }
        guard item.isApp else { return nil }
        let allApplications = urls.allSatisfy { $0.pathExtension == "app" }
        return allApplications ? nil : .openWith
    }

    /// A folder that is gone is no target: the drop falls through to pinning beside it.
    private func folderDrop(of urls: [URL], into url: URL, mask: NSDragOperation) -> DropAction? {
        // Both sides resolved the same way, so a path through a symlink and the path it points at
        // compare equal — the parent check and the folder-into-itself check both depend on it.
        let folder = url.resolvingSymlinksInPath()
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
        let sources = urls.map { $0.resolvingSymlinksInPath() }
        let volume = { (url: URL) in
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        let target = volume(folder)
        let sameVolume = target != nil && sources.allSatisfy { volume($0) == target }
        return FolderDrop.operation(for: sources, into: folder, mask: mask, sameVolume: sameVolume)
            .map { .file(folder, $0) } ?? .refused
    }

    private func fileURLs(from sender: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options)
        return (objects as? [URL]) ?? []
    }

    private func setCaret(_ index: Int?) {
        guard caretIndex != index else { return }
        caretIndex = index
        layoutCaret()
    }

    /// - Parameter ejects: the target is the Trash and the drag is disks, so it shows Eject until
    ///   the drag moves off — the Dock's cue that letting go ejects rather than deletes.
    private func setDropTarget(_ view: ItemView?, ejects: Bool = false) {
        guard dropTargetView !== view || dropTargetEjects != ejects else { return }
        if let previous = dropTargetView {
            previous.isDropTarget = false
            if dropTargetEjects { previous.icon = icon(for: previous.item) }
        }
        dropTargetView = view
        dropTargetEjects = ejects && view != nil
        view?.isDropTarget = true
        if let view, dropTargetEjects { view.icon = shownIcon(on: view) }
    }

    private func draggedItem(_ sender: NSDraggingInfo) -> DockItem? {
        guard let id = sender.draggingPasteboard.string(forType: .dockharborItem) else { return nil }
        return items.first { $0.id == id }
    }

    /// Confines Trash / Hidden Apps reordering strictly to the far-right trailing pair.
    private func clampedInsertionIndex(_ index: Int, forDragged item: DockItem?) -> Int {
        guard let item, item.isTrash || item.isOverflow,
              let trashIdx = items.firstIndex(where: \.isTrash),
              let overflowIdx = items.firstIndex(where: \.isOverflow) else {
            return index
        }
        return min(max(index, min(trashIdx, overflowIdx)), max(trashIdx, overflowIdx) + 1)
    }

    /// The disk whose own cell is being dragged, if that is what this drag is.
    private func draggedVolume(_ sender: NSDraggingInfo) -> MountedVolume? {
        draggedItem(sender)?.volume
    }
}

// MARK: - ItemViewDelegate

extension BarContentView {
    /// Where the Apps Menu launcher should hang from, for a caller that has no click to take it
    /// from — the hot key. In this view's own coordinates, so a bar part-way through sliding out
    /// still reports where the cell is going to be rather than where it currently is.
    ///
    /// The cell itself when the bar has one, so the panel opens exactly where clicking would put it.
    /// When the Apps Menu cell is switched off there is no button to point at, and the launcher
    /// falls back to the bar's leading end.
    var appsMenuAnchorInBar: NSRect {
        guard let view = itemViews.first(where: { $0.item.isAppsMenu }) else {
            return NSRect(x: bounds.minX, y: bounds.minY, width: 1, height: bounds.height)
        }
        return view.frame
    }
}

extension BarContentView: ItemViewDelegate {
    func itemViewBeginInteraction(_ view: ItemView) { beginInteraction() }
    func itemViewEndInteraction(_ view: ItemView) { endInteraction() }

    func activateVisibleSlot(_ slot: Int) -> Bool {
        guard let view = itemViews.first(where: { $0.item.slotNumber == slot }) else { return false }
        itemView(view, clicked: .activate)
        return true
    }

    func itemView(_ view: ItemView, clicked action: ClickAction) {
        // Only the plain click opens something here. ⌘-clicking a folder means "show me where this
        // is", which is a thing to do *instead of* opening its stack, not before it.
        if action == .activate {
            // The launcher owns a window rather than a menu, so it outlives this call and reports
            // back when it goes away; everything else here is synchronous.
            if view.item.isAppsMenu {
                let opened = delegate?.barContent(
                    self, showLauncherAt: view.screenFrame, onDismiss: { [weak self] in self?.endInteraction() })
                if opened == true { beginInteraction() }
                return
            }
            if view.item.isOverflow {
                let opened = delegate?.barContent(
                    self, showHiddenAppsAt: view.screenFrame, onDismiss: { [weak self] in self?.endInteraction() })
                if opened == true { beginInteraction() }
                return
            }
            // A pinned folder is a stack: it opens a list on a plain click rather than launching.
            if view.item.opensMenuOnClick,
               let menu = delegate?.barContent(self, stackMenuFor: view.item) {
                view.present(menu)
                return
            }
        }
        delegate?.barContent(self, perform: action, on: view.item)
    }

    func itemView(_ view: ItemView, scrolledBy step: Int) {
        // The label names the window that was under the pointer, which is about to change.
        tooltip.hide()
        delegate?.barContent(self, stepWindowsOf: view.item, by: step)
    }

    func itemViewMenu(for view: ItemView) -> NSMenu? {
        delegate?.barContent(self, menuFor: view.item)
    }

    func itemViewShouldBeginDrag(_ view: ItemView) -> Bool {
        if view.item.isAppsMenu || view.item.isClock { return false }
        // Trash and Hidden Apps can be dragged strictly to swap their order on the far right.
        if view.item.isTrash || view.item.isOverflow {
            return items.contains(where: \.isTrash) && items.contains(where: \.isOverflow)
        }
        // Window buttons reorder within their own app (and move the app when dragged clear of it),
        // so they are draggable too — they just have nothing to pin.
        return true
    }

    func itemViewDraggedOutOfBar(_ view: ItemView, at screenPoint: NSPoint) {
        delegate?.barContent(self, didDragOutOfBar: view.item, at: screenPoint)
    }

    func itemView(_ view: ItemView, hoverChanged isHovered: Bool) {
        guard isHovered, !isInteracting else {
            tooltip.hide()
            calendar.hide()
            return
        }
        showLabel(for: view)
    }

    /// What resting on a cell brings up: the pointer's hover, or the keyboard arriving on it.
    func showLabel(for view: ItemView) {
        guard let window else { return }

        // The clock answers with a month rather than a line of text: "Thursday 3 September" is
        // already on the bar, and what you actually want from a clock you are pointing at is the
        // rest of the month around it.
        if view.item.isClock {
            tooltip.hide()
            calendar.appearance = settings.appearance.nsAppearance
            calendar.schedule(
                beside: window.convertToScreen(convert(view.frame, to: nil)),
                edge: settings.edge,
                on: window.screen)
            return
        }
        calendar.hide()
        // The closure is only called once the pointer has rested on the cell, so sweeping the bar
        // captures nothing; see `HoverTooltip.schedule`.
        let item = view.item
        // The bar shows how far along; the label is the only place that can say how far along
        // *what*, and it is where somebody who has not worked out what the bar means finds out.
        let title = view.progress?.detail.map { "\(item.hoverTitle) — \($0)" } ?? item.hoverTitle
        tooltip.schedule(
            title,
            beside: window.convertToScreen(convert(view.frame, to: nil)),
            edge: settings.edge,
            on: window.screen,
            preview: settings.windowPreviews
                ? { [weak self] in
                    guard let self else { return nil }
                    return await self.delegate?.barContent(self, previewFor: item)
                }
                : nil)
    }
}
