import AppKit

/// Presents a preview-and-select sheet (or standalone window) before moving an application and its
/// associated `~/Library` leftovers to the Trash.
@MainActor
final class UninstallSheetController: NSObject {
    private let target: UninstallTarget
    private let onComplete: (UninstallResult) -> Void
    private let onDismiss: () -> Void
    private let homeDirectory: URL

    private let panel: NSPanel
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let progressIndicator = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")
    private let warningBanner = NSView()
    private let summaryLabel = NSTextField(labelWithString: "")
    private let totalSizeLabel = NSTextField(labelWithString: "—")
    private let selectAllButton = NSButton()
    private let deselectAllButton = NSButton()
    private let revealButton = NSButton()
    private let cancelButton = NSButton()
    private let confirmButton = NSButton()

    private weak var parentWindow: NSWindow?
    private var items: [UninstallItem] = []
    private var isScanning = true
    private var isRemoving = false
    private var scanTask: Task<Void, Never>?
    private var removalTask: Task<Void, Never>?
    private var isWaitingForExit = false
    private let installedApplications: [CatalogEntry]
    private var selfRetain: UninstallSheetController?
    private var pendingResult: UninstallResult?

    private static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private enum ColumnID {
        static let check = NSUserInterfaceItemIdentifier("check")
        static let item = NSUserInterfaceItemIdentifier("item")
        static let category = NSUserInterfaceItemIdentifier("category")
        static let size = NSUserInterfaceItemIdentifier("size")
    }

    init(
        appURL: URL,
        appName: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        installedApplications: [CatalogEntry] = [],
        onComplete: @escaping (UninstallResult) -> Void,
        onDismiss: @escaping () -> Void = {}
    ) {
        self.target = AppUninstallerService.inspect(appURL: appURL, fallbackName: appName)
        self.homeDirectory = homeDirectory
        self.installedApplications = installedApplications
        self.onComplete = onComplete
        self.onDismiss = onDismiss

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false)
        panel.title = String(localized: "Uninstall", comment: "Window title for the built-in app uninstaller")
        panel.isFloatingPanel = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 540, height: 380)
        self.panel = panel

        super.init()
        buildUI()
        updateRunningState()
        updateSummary()
    }

    func present(on parent: NSWindow?) {
        selfRetain = self
        parentWindow = parent
        if let parent, parent.isVisible {
            parent.beginSheet(panel) { [weak self] _ in
                self?.finishDismiss()
            }
        } else {
            panel.delegate = self
            panel.center()
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        }
        startScan()
    }

    private func startScan() {
        isScanning = true
        progressIndicator.isHidden = false
        progressIndicator.startAnimation(nil)
        statusLabel.stringValue = String(
            localized: "Scanning related files…",
            comment: "Status shown while the uninstaller searches ~/Library for app leftovers")
        statusLabel.isHidden = false
        confirmButton.isEnabled = false
        selectAllButton.isEnabled = false
        deselectAllButton.isEnabled = false

        let target = self.target
        let home = self.homeDirectory
        let installed = installedApplications
        scanTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                let current = AppCatalog.scan()
                return AppUninstallerService.scan(target: target, homeDirectory: home,
                    includeApplication: true, otherApplications: installed + current)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.isScanning = false
            self.progressIndicator.stopAnimation(nil)
            self.progressIndicator.isHidden = true
            self.items = found
            self.tableView.reloadData()
            self.selectAllButton.isEnabled = !found.isEmpty
            self.deselectAllButton.isEnabled = !found.isEmpty
            self.statusLabel.stringValue = found.count == 1
                ? String(
                    localized: "No extra leftover files found.",
                    comment: "Shown in uninstaller when only the .app bundle itself was found")
                : ""
            self.statusLabel.isHidden = found.count != 1
            self.updateSummary()
        }
    }

    private var matchingRunningApps: [NSRunningApplication] {
        let candidate = target.appURL.resolvingSymlinksInPath().standardizedFileURL
        return NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == candidate
        }
    }

    private func updateRunningState() {
        let running = !matchingRunningApps.isEmpty
        warningBanner.isHidden = !running
        confirmButton.title = running
            ? String(
                localized: "Quit & Move to Trash",
                comment: "Primary destructive button in uninstaller when the target app is running")
            : String(
                localized: "Move to Trash",
                comment: "Primary destructive button in uninstaller")
    }

    private func updateSummary() {
        let selected = items.filter(\.isSelected)
        let totalBytes = selected.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let formattedSize = Self.formatter.string(fromByteCount: totalBytes)
        totalSizeLabel.stringValue = selected.isEmpty ? "—" : formattedSize
        summaryLabel.stringValue = String(
            localized: "Selected: \(selected.count) · \(formattedSize)",
            comment: "Footer summary in uninstaller showing selected item count and total size")
        confirmButton.isEnabled = !isScanning && !isRemoving && !selected.isEmpty
        revealButton.isEnabled = tableView.selectedRow >= 0 && items.indices.contains(tableView.selectedRow)
    }

    // MARK: - Actions

    @objc private func toggleRowCheck(_ sender: NSButton) {
        let row = sender.tag
        guard !isRemoving, items.indices.contains(row) else { return }
        items[row].isSelected = sender.state == .on
        updateSummary()
    }

    @objc private func selectAllClicked() {
        guard !isRemoving else { return }
        for index in items.indices { items[index].isSelected = true }
        tableView.reloadData()
        updateSummary()
    }

    @objc private func deselectAllClicked() {
        guard !isRemoving else { return }
        for index in items.indices { items[index].isSelected = false }
        tableView.reloadData()
        updateSummary()
    }

    @objc private func revealSelected() {
        let row = tableView.selectedRow
        guard items.indices.contains(row) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([items[row].url])
    }

    @objc private func cancelClicked() {
        if isRemoving {
            if isWaitingForExit { removalTask?.cancel() }
            return
        }
        scanTask?.cancel()
        closeSheet()
    }

    @objc private func confirmClicked() {
        guard !isScanning, !isRemoving else { return }
        let selected = items.filter(\.isSelected)
        guard !selected.isEmpty else { return }
        guard LauncherUninstall.canTrash(target.appURL) || !selected.contains(where: { $0.kind == .application }) else {
            return
        }

        let snapshot = selected
        isRemoving = true
        tableView.reloadData()
        confirmButton.isEnabled = false
        cancelButton.isEnabled = false
        selectAllButton.isEnabled = false
        deselectAllButton.isEnabled = false
        progressIndicator.isHidden = false
        progressIndicator.startAnimation(nil)
        statusLabel.stringValue = String(
            localized: "Moving selected items to Trash…",
            comment: "Status shown while the uninstaller moves selected files to Trash")
        statusLabel.isHidden = false

        removalTask = Task { [weak self] in
            guard let self else { return }
            let running = self.matchingRunningApps
            if !running.isEmpty {
                self.isWaitingForExit = true
                self.cancelButton.isEnabled = true
                for app in running { _ = app.terminate() }
                let exited = await self.waitForExit(of: running, timeout: 4.0)
                self.isWaitingForExit = false
                if Task.isCancelled || !exited {
                    self.isRemoving = false
                    self.tableView.reloadData()
                    self.progressIndicator.stopAnimation(nil)
                    self.progressIndicator.isHidden = true
                    self.cancelButton.isEnabled = true
                    self.selectAllButton.isEnabled = true
                    self.deselectAllButton.isEnabled = true
                    self.statusLabel.stringValue = String(
                        localized: "Quit the application before uninstalling",
                        comment: "Error shown when a running app refuses to exit before uninstall")
                    self.updateRunningState()
                    self.updateSummary()
                    if Task.isCancelled { self.closeSheet() }
                    return
                }
            }

            // The bundle may have been replaced while scanning or waiting for exit.
            let current = AppUninstallerService.inspect(appURL: self.target.appURL)
            guard current.bundleID == self.target.bundleID,
                  LauncherUninstall.canTrash(self.target.appURL) else {
                self.isRemoving = false
                self.pendingResult = UninstallResult(removedApplication: false, removedURLs: [],
                    failures: [(self.target.appURL, String(localized: "Application unavailable"))])
                self.closeSheet()
                return
            }
            self.cancelButton.isEnabled = false
            let appURL = self.target.appURL
            let result = await AppUninstallerService.moveSelectedToTrash(items: snapshot, appURL: appURL)

            self.isRemoving = false
            self.progressIndicator.stopAnimation(nil)
            self.progressIndicator.isHidden = true
            self.pendingResult = result
            self.closeSheet()
        }
    }

    private func waitForExit(of apps: [NSRunningApplication], timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if apps.allSatisfy(\.isTerminated) { return true }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return apps.allSatisfy(\.isTerminated)
    }

    private func closeSheet() {
        if let parentWindow, panel.sheetParent === parentWindow {
            parentWindow.endSheet(panel)
        } else {
            panel.orderOut(nil)
            finishDismiss()
        }
    }

    private func finishDismiss() {
        scanTask?.cancel()
        scanTask = nil
        let result = pendingResult
        pendingResult = nil
        let complete = onComplete
        let dismiss = onDismiss
        selfRetain = nil
        dismiss()
        if let result { complete(result) }
    }

    // MARK: - UI Construction

    private func buildUI() {
        guard let root = panel.contentView else { return }

        // Header
        let iconView = NSImageView()
        iconView.image = NSWorkspace.shared.icon(forFile: target.appURL.path)
        iconView.imageScaling = .scaleProportionallyUpOrDown

        let nameLabel = NSTextField(labelWithString: target.appName)
        nameLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail

        var metaParts: [String] = []
        if let bundleID = target.bundleID { metaParts.append(bundleID) }
        if let version = target.version { metaParts.append(version) }
        let metaLabel = NSTextField(labelWithString: metaParts.joined(separator: " · "))
        metaLabel.font = .systemFont(ofSize: 11)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingMiddle

        totalSizeLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        totalSizeLabel.textColor = .labelColor
        totalSizeLabel.alignment = .right
        totalSizeLabel.setContentHuggingPriority(.required, for: .horizontal)

        // Running warning strip
        warningBanner.wantsLayer = true
        warningBanner.layer?.cornerRadius = 6
        warningBanner.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
        warningBanner.isHidden = true
        let warningIcon = NSImageView(
            image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage())
        warningIcon.contentTintColor = .systemOrange
        let warningText = NSTextField(wrappingLabelWithString: String(
            localized: "This application is currently running. It will be quit before uninstalling.",
            comment: "Warning banner in the uninstaller when the app is open"))
        warningText.font = .systemFont(ofSize: 12)
        warningText.textColor = .labelColor
        for v in [warningIcon, warningText] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            warningBanner.addSubview(v)
        }
        NSLayoutConstraint.activate([
            warningIcon.leadingAnchor.constraint(equalTo: warningBanner.leadingAnchor, constant: 10),
            warningIcon.centerYAnchor.constraint(equalTo: warningBanner.centerYAnchor),
            warningIcon.widthAnchor.constraint(equalToConstant: 16),
            warningIcon.heightAnchor.constraint(equalToConstant: 16),
            warningText.leadingAnchor.constraint(equalTo: warningIcon.trailingAnchor, constant: 8),
            warningText.trailingAnchor.constraint(equalTo: warningBanner.trailingAnchor, constant: -10),
            warningText.topAnchor.constraint(equalTo: warningBanner.topAnchor, constant: 7),
            warningText.bottomAnchor.constraint(equalTo: warningBanner.bottomAnchor, constant: -7),
        ])

        // Status row (spinner + note)
        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isDisplayedWhenStopped = false
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor

        // Table
        let checkColumn = NSTableColumn(identifier: ColumnID.check)
        checkColumn.width = 28
        checkColumn.minWidth = 28
        checkColumn.maxWidth = 28
        checkColumn.title = ""

        let itemColumn = NSTableColumn(identifier: ColumnID.item)
        itemColumn.width = 330
        itemColumn.minWidth = 200
        itemColumn.resizingMask = .autoresizingMask
        itemColumn.title = String(localized: "Item", comment: "Uninstaller table column: file or folder name")

        let categoryColumn = NSTableColumn(identifier: ColumnID.category)
        categoryColumn.width = 140
        categoryColumn.minWidth = 100
        categoryColumn.title = String(localized: "Category", comment: "Uninstaller table column: leftover category")

        let sizeColumn = NSTableColumn(identifier: ColumnID.size)
        sizeColumn.width = 86
        sizeColumn.minWidth = 70
        sizeColumn.title = String(localized: "Size", comment: "Uninstaller table column: disk size")
        sizeColumn.headerCell.alignment = .right

        tableView.addTableColumn(checkColumn)
        tableView.addTableColumn(itemColumn)
        tableView.addTableColumn(categoryColumn)
        tableView.addTableColumn(sizeColumn)
        tableView.rowHeight = 40
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(revealSelected)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder

        // Footer caption
        let noteLabel = NSTextField(labelWithString: String(
            localized: "Items will be moved to the Trash so you can restore them later.",
            comment: "Safety reassurance shown in the uninstaller sheet"))
        noteLabel.font = .systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor

        selectAllButton.title = String(localized: "Select All", comment: "Uninstaller button: check every row")
        selectAllButton.bezelStyle = .rounded
        selectAllButton.controlSize = .small
        selectAllButton.target = self
        selectAllButton.action = #selector(selectAllClicked)

        deselectAllButton.title = String(localized: "Deselect All", comment: "Uninstaller button: uncheck every row")
        deselectAllButton.bezelStyle = .rounded
        deselectAllButton.controlSize = .small
        deselectAllButton.target = self
        deselectAllButton.action = #selector(deselectAllClicked)

        revealButton.title = String(localized: "Show in Finder", comment: "Menu item: reveal this item in Finder")
        revealButton.bezelStyle = .rounded
        revealButton.controlSize = .small
        revealButton.target = self
        revealButton.action = #selector(revealSelected)
        revealButton.isEnabled = false

        summaryLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        summaryLabel.textColor = .secondaryLabelColor

        cancelButton.title = String(localized: "Cancel")
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)

        confirmButton.title = String(
            localized: "Move to Trash",
            comment: "Primary destructive button in uninstaller")
        confirmButton.bezelStyle = .rounded
        confirmButton.hasDestructiveAction = true
        confirmButton.keyEquivalent = "\r"
        confirmButton.target = self
        confirmButton.action = #selector(confirmClicked)

        let views: [NSView] = [
            iconView, nameLabel, metaLabel, totalSizeLabel,
            warningBanner, scrollView, progressIndicator, statusLabel,
            noteLabel, selectAllButton, deselectAllButton, revealButton,
            summaryLabel, cancelButton, confirmButton,
        ]
        for v in views {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            iconView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44),

            nameLabel.topAnchor.constraint(equalTo: iconView.topAnchor, constant: 2),
            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: totalSizeLabel.leadingAnchor, constant: -12),

            metaLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            metaLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: totalSizeLabel.leadingAnchor, constant: -12),

            totalSizeLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            totalSizeLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),

            warningBanner.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 12),
            warningBanner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            warningBanner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),

            scrollView.topAnchor.constraint(equalTo: warningBanner.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            scrollView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -6),

            progressIndicator.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            progressIndicator.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            progressIndicator.widthAnchor.constraint(equalToConstant: 14),
            progressIndicator.heightAnchor.constraint(equalToConstant: 14),

            statusLabel.leadingAnchor.constraint(equalTo: progressIndicator.trailingAnchor, constant: 6),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -18),
            statusLabel.bottomAnchor.constraint(equalTo: noteLabel.topAnchor, constant: -4),
            statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 14),

            noteLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            noteLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            noteLabel.bottomAnchor.constraint(equalTo: selectAllButton.topAnchor, constant: -10),

            selectAllButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            selectAllButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),

            deselectAllButton.leadingAnchor.constraint(equalTo: selectAllButton.trailingAnchor, constant: 6),
            deselectAllButton.centerYAnchor.constraint(equalTo: selectAllButton.centerYAnchor),

            revealButton.leadingAnchor.constraint(equalTo: deselectAllButton.trailingAnchor, constant: 6),
            revealButton.centerYAnchor.constraint(equalTo: selectAllButton.centerYAnchor),

            summaryLabel.leadingAnchor.constraint(greaterThanOrEqualTo: revealButton.trailingAnchor, constant: 8),
            summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor, constant: -10),
            summaryLabel.centerYAnchor.constraint(equalTo: selectAllButton.centerYAnchor),

            cancelButton.trailingAnchor.constraint(equalTo: confirmButton.leadingAnchor, constant: -8),
            cancelButton.centerYAnchor.constraint(equalTo: selectAllButton.centerYAnchor),

            confirmButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            confirmButton.centerYAnchor.constraint(equalTo: selectAllButton.centerYAnchor),
        ])
    }
}

// MARK: - Window delegate

extension UninstallSheetController: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool { !isRemoving }

    func windowWillClose(_ notification: Notification) {
        finishDismiss()
    }
}

// MARK: - Table view

extension UninstallSheetController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        revealButton.isEnabled = tableView.selectedRow >= 0 && items.indices.contains(tableView.selectedRow)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row), let id = tableColumn?.identifier else { return nil }
        let entry = items[row]

        switch id {
        case ColumnID.check:
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRowCheck(_:)))
            button.state = entry.isSelected ? .on : .off
            button.isEnabled = !isRemoving
            button.tag = row
            return button

        case ColumnID.item:
            let cell = NSTableCellView()
            let icon = NSImageView()
            icon.image = NSWorkspace.shared.icon(forFile: entry.url.path)
            icon.imageScaling = .scaleProportionallyUpOrDown
            let title = NSTextField(labelWithString: entry.displayName)
            title.font = .systemFont(ofSize: 12, weight: entry.kind == .application ? .semibold : .regular)
            title.lineBreakMode = .byTruncatingMiddle
            let path = NSTextField(labelWithString: entry.displayPath(homeDirectory: homeDirectory))
            path.font = .systemFont(ofSize: 10)
            path.textColor = .secondaryLabelColor
            path.lineBreakMode = .byTruncatingMiddle
            for v in [icon, title, path] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(v)
            }
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 24),
                icon.heightAnchor.constraint(equalToConstant: 24),
                title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                title.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                title.topAnchor.constraint(equalTo: cell.topAnchor, constant: 5),
                path.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                path.trailingAnchor.constraint(equalTo: title.trailingAnchor),
                path.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
            ])
            return cell

        case ColumnID.category:
            let cell = NSTableCellView()
            let label = NSTextField(labelWithString: entry.kind.title)
            label.font = .systemFont(ofSize: 11)
            label.textColor = entry.requiresReview ? .systemOrange : .secondaryLabelColor
            if entry.requiresReview {
                label.stringValue += " ⚠︎"
                label.toolTip = String(localized: "Review before removing")
            }
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell

        case ColumnID.size:
            let cell = NSTableCellView()
            let label = NSTextField(labelWithString: Self.formatter.string(fromByteCount: entry.sizeBytes))
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .labelColor
            label.alignment = .right
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell

        default:
            return nil
        }
    }
}
