import AppKit

// MARK: - Window

extension LauncherPanelController: NSWindowDelegate {
    /// Clicking anywhere else — another app, the desktop, the bar — dismisses, which is what a menu
    /// does and what the user expects from something that took their focus.
    func windowDidResignKey(_ notification: Notification) {
        if shouldDismissOnResignKey { close() }
    }

    var shouldDismissOnResignKey: Bool {
        !isTearingDown && !isPinned && !grid.isDragging && menuDepth == 0 && modalDepth == 0
            && (!showingToolbox || (toolbox?.isPinned != true && toolbox?.isPresentingModal != true))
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
        if showingToolbox {
            if selector == #selector(NSResponder.cancelOperation(_:)) { return handleToolboxEscape(searchFocused: true) }
            if selector == #selector(NSResponder.insertNewline(_:)) { return true }
            return false
        }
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
                else if !isPinned { close() }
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

/// Draws its own selection so the highlight is a soft macOS HIG frosted pill rather than a harsh
/// full-width blue bar, and stays readable across the neutral HUD material.
final class LauncherRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set { _ = newValue }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 10, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.08)).setFill()
        path.fill()
        (isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.08)).setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    /// A group row is drawn as an opaque gradient slab with a rule under it — a source-list look
    /// that reads as a seam across the blur here. The panel's own material is the background.
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSeparator(in dirtyRect: NSRect) {}
}

final class LauncherAppCell: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier, iconSize: CGFloat) {
        super.init(frame: .zero)
        self.identifier = identifier

        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 13.5, weight: .regular)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        imageView = image
        textField = label

        for view in [image, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: iconSize),
            image.heightAnchor.constraint(equalToConstant: iconSize),

            label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 11),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            textField?.textColor = .labelColor
        }
    }
}

final class LauncherHeaderCell: NSTableCellView {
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
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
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
