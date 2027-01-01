import AppKit
import Foundation
import Testing
@testable import DockHarbor

private func launcherEntry(_ name: String, root: String = "/Applications", bundleID: String? = nil) -> CatalogEntry {
    var entry = CatalogEntry(url: URL(fileURLWithPath: "\(root)/\(name).app"), name: name)
    entry.bundleID = bundleID
    return entry
}

@MainActor
private func launcherTileButtons(in view: NSView?) -> [NSButton] {
    guard let view else { return [] }
    if let button = view as? NSButton { return [button] }
    return view.subviews.flatMap { launcherTileButtons(in: $0) }
}

@Test func mixedLauncherGridHasNoOverlapsAtDifferentWidths() {
    let apps = (0..<14).map { LauncherApplication(launcherEntry("App\($0)")) }
    var items = apps.map(LauncherItem.app)
    items.insert(.folder(LauncherFolder(title: "Large", style: .large2x2, apps: [])), at: 1)
    items.insert(.folder(LauncherFolder(title: "Medium", style: .medium2x1, apps: [])), at: 4)
    for columns in 1...9 {
        let placements = LauncherGridLayout.place(items, columns: columns)
        #expect(placements.map(\.id) == items.map(\.id))
        var cells: Set<Int> = []
        for p in placements {
            #expect(p.column + p.width <= columns)
            for row in p.row..<(p.row + p.height) {
                for column in p.column..<(p.column + p.width) {
                    #expect(cells.insert(row * columns + column).inserted)
                }
            }
        }
    }
}

@Test func launcherFolderMergeMoveDissolvePreserveMembership() throws {
    let entries = ["A", "B", "C"].map { launcherEntry($0) }
    var layout = LauncherLayout()
    entries.forEach { layout.add($0, catalog: entries) }
    let ids = layout.items.map(\.id)
    layout.merge(ids[0], into: ids[1], title: "Folder")
    #expect(layout.items.count == 2)
    guard case .folder(let folder) = layout.items[0] else { Issue.record("Folder missing"); return }
    #expect(folder.apps.map(\.id) == [ids[1], ids[0]])
    layout.moveApp(folder.apps[0], to: nil, before: ids[2])
    #expect(layout.items.count == 3)
    layout.dissolve(folder.id)
    #expect(Set(layout.applications.map(\.id)) == Set(ids))
    #expect(layout.isValid)
    let encoded = try JSONEncoder().encode(layout)
    #expect(try JSONDecoder().decode(LauncherLayout.self, from: encoded) == layout)
}

@Test func launcherApplicationsKeepPositionsAcrossRemovalAndReinstall() {
    let original = launcherEntry("Example", bundleID: "test.launcher.example")
    let moved = launcherEntry("Example", root: "/Users/test/Applications", bundleID: original.bundleID)
    var layout = LauncherLayout()
    layout.add(original, catalog: [original])
    let id = layout.items[0].id
    layout.reconcile(with: [])
    #expect(layout.items[0].id == id)
    #expect(layout.applications[0].resolve(in: []) == nil)
    layout.reconcile(with: [moved])
    #expect(layout.items[0].id == id)
    #expect(layout.applications[0].path == moved.url?.path)
}

@Test func launcherDuplicateBundlesNeverSubstituteTheOtherCopy() {
    let first = launcherEntry("Example", bundleID: "test.launcher.example")
    let second = launcherEntry("Example", root: "/Users/test/Applications", bundleID: first.bundleID)
    var layout = LauncherLayout()
    layout.add(first, catalog: [first, second])
    layout.add(second, catalog: [first, second])
    #expect(layout.applications.count == 2)
    layout.reconcile(with: [second])
    #expect(layout.applications[0].resolve(in: [second]) == nil)
    #expect(layout.applications[1].resolve(in: [second]) == second)
}

@Test func launcherSearchMatchesPinyinAndInitials() {
    let app = launcherEntry("网易有道翻译")
    #expect(LauncherContent.matches(in: [app], query: "wangyiyoudaofanyi") == [app])
    #expect(LauncherContent.matches(in: [app], query: "wyydfy") == [app])
    #expect(LauncherContent.matches(in: [app], query: "有道") == [app])
}

@MainActor
@Test func launcherLayoutStoreRejectsInvalidDataAndPersistsValidLayout() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = LauncherLayoutStore(directory: root)
    let app = launcherEntry("Example")
    var layout = LauncherLayout()
    layout.add(app, catalog: [app])
    try store.save(layout)
    #expect(LauncherLayoutStore(directory: root).layout == layout)
    var invalid = layout
    invalid.items += layout.items
    #expect(throws: (any Error).self) { try store.save(invalid) }
    #expect(store.layout == layout)
}

@MainActor
@Test func launcherMonitorDetectsApplicationDirectoryChanges() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let monitor = AppDirectoryMonitor()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        monitor.stop()
        try? FileManager.default.removeItem(at: root)
    }
    var changes = 0
    monitor.start(roots: [root]) { changes += 1 }
    try await Task.sleep(for: .milliseconds(400))
    let app = root.appendingPathComponent("Example.app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    for _ in 0..<60 where changes == 0 { try await Task.sleep(for: .milliseconds(50)) }
    #expect(changes > 0)
    monitor.stop()
}

@MainActor
@Test func launcherAppKitGridBuildsMixedSizeFoldersAndTheirContents() {
    let entries = ["A", "B", "C", "D", "E", "F"].map { launcherEntry($0) }
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Example", style: .medium2x1, apps: Array(apps.prefix(5)))
    let grid = LauncherGridView(frame: .zero)
    let items: [LauncherItem] = [.folder(folder), .app(apps[5])]
    grid.configure(items: items, catalog: entries, folderID: nil, width: 720, height: 380)
    #expect(grid.subviews.count == 2)
    #expect(grid.frame.width == 720)
    grid.configure(items: items, catalog: entries, folderID: nil, width: 340, height: 280)
    #expect(grid.subviews.count == 2)
    #expect(grid.frame.width == 340)
    grid.configure(items: items, catalog: entries, folderID: folder.id, width: 340, height: 280)
    #expect(grid.subviews.count == 2)
}

@Test func desktopIncludesAllAppsWithoutChangingFoldersOrDuplicatingEntries() {
    let entries = ["Alpha", "Beta", "Gamma"].map { launcherEntry($0, bundleID: "test.\($0)") }
    var layout = LauncherLayout()
    layout.includeInstalledApps(Array(entries.prefix(2)))
    let ids = layout.items.map(\.id)
    layout.merge(ids[0], into: ids[1], title: "My folder")
    let folderID = layout.items[0].id
    layout.includeInstalledApps(entries)
    #expect(layout.items.count == 2)
    #expect(layout.items[0].id == folderID)
    #expect(layout.applications.count == 3)
    let snapshot = layout
    layout.includeInstalledApps(entries)
    #expect(layout == snapshot)
}

@Test func moveAppBeforeItselfInsideFolderDoesNotTeleportToEnd() {
    let entries = ["A", "B", "C", "D"].map { launcherEntry($0, bundleID: "test.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Work", apps: apps)
    var layout = LauncherLayout(items: [.folder(folder)])

    layout.moveApp(apps[2], to: folder.id, before: apps[2].id)
    guard case .folder(let updated) = layout.items.first else {
        Issue.record("Folder missing")
        return
    }
    #expect(updated.apps.map(\.id) == apps.map(\.id))
}

@Test func moveAppBeforeItselfAtDesktopRootDoesNotTeleportToEnd() {
    let entries = ["A", "B", "C", "D"].map { launcherEntry($0, bundleID: "test.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    var layout = LauncherLayout(items: apps.map(LauncherItem.app))

    layout.moveApp(apps[1], to: nil, before: apps[1].id)
    #expect(layout.items.map(\.id) == apps.map(\.id))
}

@Test func catalogIndexResolvesExactMovedAndPathBoundEntries() {
    let exact = launcherEntry("Exact", bundleID: "test.exact")
    let moved = launcherEntry("Moved", root: "/Users/test/Applications", bundleID: "test.moved")
    let dup1 = launcherEntry("Dup", root: "/Applications", bundleID: "test.dup")
    let dup2 = launcherEntry("Dup", root: "/Users/test/Applications", bundleID: "test.dup")
    let catalog = [exact, moved, dup1, dup2]
    let index = LauncherCatalogIndex(catalog)

    let exactApp = LauncherApplication(exact)
    #expect(exactApp.resolve(in: index) == exact)

    var movedApp = LauncherApplication(launcherEntry("Moved", root: "/Applications", bundleID: "test.moved"))
    #expect(movedApp.resolve(in: index) == moved)
    movedApp.pathBound = true
    #expect(movedApp.resolve(in: index) == nil)

    let missingDup = LauncherApplication(launcherEntry("Dup", root: "/opt/Dup", bundleID: "test.dup"))
    #expect(missingDup.resolve(in: index) == nil)
}

@MainActor
@Test func launcherGridDropTargetBridgesGapsAndRowEnds() {
    let a = UUID(), b = UUID(), c = UUID()
    let targets = [
        LauncherGridView.Target(id: a, frame: NSRect(x: 12, y: 12, width: 88, height: 88)),
        LauncherGridView.Target(id: b, frame: NSRect(x: 106, y: 12, width: 88, height: 88)),
        LauncherGridView.Target(id: c, frame: NSRect(x: 200, y: 12, width: 88, height: 88)),
    ]

    // Dropping right in the 6pt gap between A and B resolves cleanly instead of failing.
    let gap = LauncherGridView.resolveDropTarget(
        at: NSPoint(x: 103, y: 50), in: targets, excluding: c, spacing: 6)
    #expect(gap?.target.id == a || gap?.target.id == b)
    #expect(gap != nil)

    // Dropping in trailing space past the last tile snaps after C.
    let trailing = LauncherGridView.resolveDropTarget(
        at: NSPoint(x: 340, y: 50), in: targets, excluding: a, spacing: 6)
    #expect(trailing?.target.id == c)
    #expect(trailing?.after == true)

    // Dropping back onto the dragged tile itself is a clean no-op.
    let selfHit = LauncherGridView.resolveDropTarget(
        at: NSPoint(x: 140, y: 50), in: targets, excluding: b, spacing: 6)
    #expect(selfHit == nil)
}

@MainActor
@Test func launcherGridReusesTileViewsAcrossWidthChangesAndFolderToggles() {
    let entries = ["A", "B", "C", "D"].map { launcherEntry($0, bundleID: "test.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Group", style: .small1x1, apps: Array(apps.prefix(2)))
    let items: [LauncherItem] = [.folder(folder), .app(apps[2]), .app(apps[3])]

    let grid = LauncherGridView(frame: .zero)
    grid.configure(items: items, catalog: entries, folderID: nil, width: 720, height: 380)
    let initialTiles = grid.subviews
    #expect(initialTiles.count == 3)

    // Resizing the panel updates frames while reusing the exact same NSView instances.
    grid.configure(items: items, catalog: entries, folderID: nil, width: 520, height: 380)
    #expect(grid.subviews.count == 3)
    for (before, after) in zip(initialTiles, grid.subviews) {
        #expect(before === after)
    }

    // Opening a folder reparents the root tiles into the background layer without rebuilding them.
    grid.configure(items: items, catalog: entries, folderID: folder.id, width: 520, height: 380, visibleOriginY: 40)
    #expect(grid.subviews.count == 2)
    let backgroundTiles = grid.subviews[0].subviews
    #expect(backgroundTiles.count == 3)
    for (before, after) in zip(initialTiles, backgroundTiles) {
        #expect(before === after)
    }

    // Closing the folder restores the exact same tile instances back onto the grid root.
    grid.configure(items: items, catalog: entries, folderID: nil, width: 520, height: 380)
    #expect(grid.subviews.count == 3)
    for (before, after) in zip(initialTiles, grid.subviews) {
        #expect(before === after)
    }
}

@Test func folderDropOutsideRequiresArmedConfirmationAndStaysLatched() {
    #expect(!LauncherGridView.shouldDropOutsideFolder(folderOpen: true, pointInsideFolder: false, outsideArmed: false))
    #expect(LauncherGridView.shouldDropOutsideFolder(folderOpen: true, pointInsideFolder: false, outsideArmed: true))
    // Once armed, moving back over the old expanded folder area stays in desktop drop mode so
    // the app can be placed directly beside the collapsed folder.
    #expect(LauncherGridView.shouldDropOutsideFolder(folderOpen: true, pointInsideFolder: true, outsideArmed: true))
    #expect(!LauncherGridView.shouldDropOutsideFolder(folderOpen: false, pointInsideFolder: false, outsideArmed: true))
}

@MainActor
@Test func folderDragGhostUsesFullSizePreviewInsteadOfTinySymbol() {
    let entries = ["A", "B"].map { launcherEntry($0, bundleID: "test.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Group", style: .large2x2, apps: apps)
    let grid = LauncherGridView(frame: .zero)
    grid.configure(items: [.folder(folder)], catalog: entries, folderID: nil, width: 520, height: 320)

    let ghost = grid.dragGhostImage(for: folder.id)
    #expect(ghost.size.width >= 52)
    #expect(ghost.size.height >= 52)
}

@Test func folderBestInsertionReachesFarRightFor2x2And2x1WithoutWrapping() {
    let apps = (0..<20).map { LauncherApplication(launcherEntry("App\($0)", bundleID: "test.app.\($0)")) }

    // 2x2 folder dragged from row 2 to the far-right corner of row 0 on a 7-column grid.
    let folder2x2 = LauncherFolder(title: "TwoByTwo", style: .large2x2, apps: [])
    var items2x2: [LauncherItem] = apps.prefix(14).map(LauncherItem.app)
        + [.folder(folder2x2)]
        + apps.dropFirst(14).map(LauncherItem.app)
    let drop2x2 = LauncherGridLayout.bestInsertion(
        for: folder2x2.id, in: items2x2, columns: 7, targetCenterX: 6.8, targetCenterY: 0.4)
    #expect(drop2x2?.placement == LauncherGridPlacement(id: folder2x2.id, column: 5, row: 0, width: 2, height: 2))

    var layout2x2 = LauncherLayout(items: items2x2)
    layout2x2.reorder(folder2x2.id, before: drop2x2?.before)
    let actual2x2 = LauncherGridLayout.place(layout2x2.items, columns: 7).first(where: { $0.id == folder2x2.id })
    #expect(actual2x2 == drop2x2?.placement)

    // 2x1 folder dragged to the far-right corner of row 0 on a 7-column grid lands at column 5..6.
    let folder2x1 = LauncherFolder(title: "TwoByOne", style: .medium2x1, apps: [])
    items2x2.append(.folder(folder2x1))
    let drop2x1 = LauncherGridLayout.bestInsertion(
        for: folder2x1.id, in: items2x2, columns: 7, targetCenterX: 6.9, targetCenterY: 0.5)
    #expect(drop2x1?.placement == LauncherGridPlacement(id: folder2x1.id, column: 5, row: 0, width: 2, height: 1))

    var layout2x1 = LauncherLayout(items: items2x2)
    layout2x1.reorder(folder2x1.id, before: drop2x1?.before)
    let actual2x1 = LauncherGridLayout.place(layout2x1.items, columns: 7).first(where: { $0.id == folder2x1.id })
    #expect(actual2x1 == drop2x1?.placement)
}

@Test func folderBestInsertionPreviewMatchesPostReorderPlacementAcrossMixedGrid() {
    let apps = (0..<18).map { LauncherApplication(launcherEntry("App\($0)", bundleID: "test.mix.\($0)")) }
    let targetFolder = LauncherFolder(title: "Target", style: .large2x2, apps: [])
    let otherFolder = LauncherFolder(title: "Other", style: .medium2x1, apps: [])
    var items: [LauncherItem] = [.folder(targetFolder)] + apps.prefix(6).map(LauncherItem.app)
        + [.folder(otherFolder)] + apps.dropFirst(6).map(LauncherItem.app)

    // Sample across the entire 7-column grid, including far-right and bottom-trailing positions.
    for row in [0.4, 1.4, 2.4, 3.6, 5.5] {
        for col in [0.2, 1.5, 3.0, 4.8, 6.2, 6.9] {
            let resolved = LauncherGridLayout.bestInsertion(
                for: targetFolder.id, in: items, columns: 7, targetCenterX: col, targetCenterY: row)
            #expect(resolved != nil)
            if let resolved {
                var layout = LauncherLayout(items: items)
                layout.reorder(targetFolder.id, before: resolved.before)
                let placed = LauncherGridLayout.place(layout.items, columns: 7)
                    .first(where: { $0.id == targetFolder.id })
                #expect(placed == resolved.placement)
            }
        }
    }

    // Dropping back onto the folder's own footprint keeps its original index (no-op).
    let stay = LauncherGridLayout.bestInsertion(
        for: targetFolder.id, in: items, columns: 7, targetCenterX: 1.0, targetCenterY: 1.0)
    #expect(stay?.insertionIndex == 0)

    // Dragging well below the last row moves the folder to the very end (before == nil).
    items = [.folder(targetFolder)] + apps.prefix(6).map(LauncherItem.app)
    let append = LauncherGridLayout.bestInsertion(
        for: targetFolder.id, in: items, columns: 7, targetCenterX: 3.5, targetCenterY: 4.0)
    #expect(append?.before == nil)
    #expect(append?.insertionIndex == 6)
}

@Test func launcherLayoutFilteredApplicationsPreservesOrderAndFolderIdentities() {
    let entries = ["Alpha", "Beta", "Gamma", "Delta"].map { launcherEntry($0, bundleID: "test.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Group", apps: [apps[1], apps[2]])
    let layout = LauncherLayout(items: [.app(apps[0]), .folder(folder)])

    let urls = [
        entries[2].url!, // inside folder
        entries[0].url!, // at desktop root
        entries[2].url!, // duplicate should be collapsed
        entries[3].url!, // outside layout (from catalog)
    ]
    let filtered = layout.filteredApplications(matchingURLs: urls, catalog: entries)
    #expect(filtered.count == 3)
    #expect(filtered[0].id == apps[2].id)
    #expect(filtered[1].id == apps[0].id)
    #expect(filtered[2].applications.first?.name == "Delta")
}


@MainActor
@Test func launcherGridRefreshesCachedTilesAfterIconRevisionChanges() {
    let entry = launcherEntry("IconChange", bundleID: "test.icon.change")
    let items: [LauncherItem] = [.app(LauncherApplication(entry))]
    let grid = LauncherGridView(frame: .zero)
    grid.configure(items: items, catalog: [entry], folderID: nil, width: 720, height: 380)
    let original = grid.subviews.first
    IconService.shared.clear()
    grid.configure(items: items, catalog: [entry], folderID: nil, width: 720, height: 380)
    #expect(original !== grid.subviews.first)
}

@MainActor
@Test func medium2x1FolderRendersThreeDirectIconsAndOverflowCountInTitle() {
    let entries = (1...5).map { launcherEntry("App\($0)", bundleID: "test.m2x1.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Tools", style: .medium2x1, apps: apps)
    let grid = LauncherGridView(frame: .zero)
    grid.configure(items: [.folder(folder)], catalog: entries, folderID: nil, width: 720, height: 380)

    let tile = grid.subviews.first
    #expect(tile != nil)
    let buttons = launcherTileButtons(in: tile)
    // 3 icon-only direct launch buttons + 1 title button
    #expect(buttons.count == 4)
    let directButtons = buttons.filter { $0.imagePosition == .imageOnly }
    #expect(directButtons.count == 3)
    #expect(directButtons.map(\.toolTip) == ["App1", "App2", "App3"])
    #expect(directButtons.allSatisfy { $0.title.isEmpty })

    let titleButton = buttons.first { $0.imagePosition == .noImage }
    #expect(titleButton?.title.contains("+2") == true)
    #expect(titleButton?.title.contains("Tools") == true)
}

@MainActor
@Test func large2x2FolderRendersNineDirectIconsOrEightPlusOverflowPreview() {
    let entries = (1...11).map { launcherEntry("App\($0)", bundleID: "test.l2x2.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let grid = LauncherGridView(frame: .zero)

    // <= 9 apps: all 9 slots are direct launch icon-only buttons + 1 title button.
    let nineFolder = LauncherFolder(title: "Nine", style: .large2x2, apps: Array(apps.prefix(9)))
    grid.configure(items: [.folder(nineFolder)], catalog: entries, folderID: nil, width: 720, height: 380)
    let nineButtons = launcherTileButtons(in: grid.subviews.first)
    let nineDirect = nineButtons.filter { $0.imagePosition == .imageOnly }
    #expect(nineDirect.count == 9)
    #expect(nineDirect.map(\.toolTip) == (1...9).map { "App\($0)" })
    #expect(nineButtons.contains { $0.imagePosition == .noImage && $0.title == "Nine" })

    // > 9 apps: first 8 slots are direct launch buttons, 9th slot is 2x2 mini-preview to open folder.
    let elevenFolder = LauncherFolder(id: nineFolder.id, title: "Eleven", style: .large2x2, apps: apps)
    grid.configure(items: [.folder(elevenFolder)], catalog: entries, folderID: nil, width: 720, height: 380)
    let elevenButtons = launcherTileButtons(in: grid.subviews.first)
    let elevenIcons = elevenButtons.filter { $0.imagePosition == .imageOnly }
    #expect(elevenIcons.count == 9)
    #expect(elevenIcons.prefix(8).map(\.toolTip) == (1...8).map { "App\($0)" })
    #expect(elevenIcons.last?.toolTip == String(localized: "Open Folder"))
}

@MainActor
@Test func folderStyleSwitchRebuildsTileViewInPlace() {
    let entries = (1...4).map { launcherEntry("App\($0)", bundleID: "test.style.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let folderID = UUID()
    let grid = LauncherGridView(frame: .zero)

    let small = LauncherFolder(id: folderID, title: "Box", style: .small1x1, apps: apps)
    grid.configure(items: [.folder(small)], catalog: entries, folderID: nil, width: 720, height: 380)
    let smallView = grid.subviews.first
    #expect(smallView != nil)

    let medium = LauncherFolder(id: folderID, title: "Box", style: .medium2x1, apps: apps)
    grid.configure(items: [.folder(medium)], catalog: entries, folderID: nil, width: 720, height: 380)
    let mediumView = grid.subviews.first
    #expect(mediumView !== smallView)
    #expect(launcherTileButtons(in: mediumView).filter { $0.imagePosition == .imageOnly }.count == 3)

    let large = LauncherFolder(id: folderID, title: "Box", style: .large2x2, apps: apps)
    grid.configure(items: [.folder(large)], catalog: entries, folderID: nil, width: 720, height: 380)
    let largeView = grid.subviews.first
    #expect(largeView !== mediumView)
    #expect(launcherTileButtons(in: largeView).filter { $0.imagePosition == .imageOnly }.count == 4)
}

@Test func mergeZoneRectCoversExactCenterFiftyPercent() {
    let frame = NSRect(x: 100, y: 200, width: 88, height: 88)
    let zone = LauncherGridView.mergeZoneRect(for: frame)
    #expect(zone == NSRect(x: 122, y: 222, width: 44, height: 44))
    #expect(zone.contains(NSPoint(x: 144, y: 244)))
    #expect(!zone.contains(NSPoint(x: 110, y: 244)))
    #expect(!zone.contains(NSPoint(x: 178, y: 244)))
}

@MainActor
@Test func draggingAppAndFolderTilesCompletesMouseTrackingAndEmitsDrop() async throws {
    let entries = ["A", "B", "C", "D"].map { launcherEntry($0, bundleID: "test.drag.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Group", style: .medium2x1, apps: [apps[2], apps[3]])
    let items: [LauncherItem] = [.app(apps[0]), .app(apps[1]), .folder(folder)]

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
        styleMask: .borderless,
        backing: .buffered,
        defer: false)
    let grid = LauncherGridView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
    window.contentView?.addSubview(grid)
    grid.configure(items: items, catalog: entries, folderID: nil, width: 520, height: 320)
    window.orderFront(nil)
    defer { window.orderOut(nil) }

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = LauncherLayoutStore(directory: root)
    try store.save(LauncherLayout(items: items))
    let controller = LauncherPanelController(
        catalog: AppCatalogService(scan: { _ in entries }),
        recents: RecentAppsService(persistence: Persistence(directory: root)),
        layoutStore: store)
    var drops: [(UUID, LauncherGridView.Drop)] = []
    grid.onDrop = { id, drop in
        drops.append((id, drop))
        controller.dropItem(id, drop: drop)
        grid.configure(items: store.layout.items, catalog: entries, folderID: nil,
                       width: 520, height: 320, positions: store.layout.positions,
                       savedColumns: store.layout.gridColumns)
    }


    // Drag app A from (0, 0) to empty slot (0, 1).
    let tileA = try #require(grid.subviews.first)
    sendLauncherDrag(window: window, grid: grid,
        from: NSPoint(x: tileA.frame.midX, y: tileA.frame.midY),
        to: NSPoint(x: tileA.frame.midX, y: tileA.frame.midY + grid.rootGridMetrics.cell))
    grid.cancelDrag()
    try #require(drops.count == 1)
    #expect(LauncherLayoutStore(directory: root).layout.positions[apps[0].id] == LauncherGridPoint(column: 0, row: 1))
    #expect(drops[0].0 == apps[0].id)
    #expect(drops[0].1.gridTarget == LauncherGridPoint(column: 0, row: 1))
    #expect(drops[0].1.solvedPlacements?.first(where: { $0.id == apps[0].id })?.row == 1)
    #expect(tileA.alphaValue == 1)

    // Drag medium2x1 folder from one of its child icon buttons down to row 1.
    drops.removeAll()
    let folderTile = try #require(grid.subviews.first(where: { $0.subviews.count > 1 && $0.frame.width > 150 }))
    let childButton = try #require(launcherTileButtons(in: folderTile).first { $0.imagePosition == .imageOnly })
    let childCenter = grid.convert(NSPoint(x: childButton.bounds.midX, y: childButton.bounds.midY), from: childButton)
    sendLauncherDrag(window: window, grid: grid,
        from: childCenter,
        to: NSPoint(x: childCenter.x, y: childCenter.y + grid.rootGridMetrics.cell))
    grid.cancelDrag()
    try #require(drops.count == 1)
    #expect(drops[0].0 == folder.id)
    #expect(drops[0].1.gridTarget == LauncherGridPoint(column: 2, row: 1))
    #expect(LauncherLayoutStore(directory: root).layout.positions[folder.id] == LauncherGridPoint(column: 2, row: 1))
    #expect(folderTile.alphaValue == 1)
}

@MainActor
private func sendLauncherDrag(window: NSWindow, grid: LauncherGridView, from gridStart: NSPoint, to gridEnd: NSPoint) {
    let winStart = grid.convert(gridStart, to: nil)
    let winMid = grid.convert(NSPoint(x: (gridStart.x + gridEnd.x) / 2, y: (gridStart.y + gridEnd.y) / 2), to: nil)
    let winEnd = grid.convert(gridEnd, to: nil)
    let down = NSEvent.mouseEvent(
        with: .leftMouseDown, location: winStart, modifierFlags: [],
        timestamp: 1, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    let drag1 = NSEvent.mouseEvent(
        with: .leftMouseDragged, location: winMid, modifierFlags: [],
        timestamp: 2, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    let drag2 = NSEvent.mouseEvent(
        with: .leftMouseDragged, location: winEnd, modifierFlags: [],
        timestamp: 3, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    let up = NSEvent.mouseEvent(
        with: .leftMouseUp, location: winEnd, modifierFlags: [],
        timestamp: 4, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    window.sendEvent(down)
    window.sendEvent(drag1)
    window.sendEvent(drag2)
    window.sendEvent(up)
}

@MainActor
@Test func largeFolderVerticalDragPreservesColumnFromEachCorner() throws {
    let entries = (0..<9).map { launcherEntry("Corner\($0)") }
    let folder = LauncherFolder(title: "Large", style: .large2x2, apps: entries.map(LauncherApplication.init))
    let items = [LauncherItem.folder(folder)]
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                          styleMask: .borderless, backing: .buffered, defer: false)
    let grid = LauncherGridView(frame: NSRect(x: 0, y: 0, width: 520, height: 420))
    window.contentView?.addSubview(grid)
    window.orderFront(nil)
    defer { window.orderOut(nil) }

    for corner in [0, 2, 6, 8] {
        grid.cancelDrag()
        grid.configure(items: items, catalog: entries, folderID: nil, width: 520, height: 420,
                       positions: [folder.id: LauncherGridPoint(column: 2, row: 0)], savedColumns: 5)
        let tile = try #require(grid.subviews.first)
        let buttons = launcherTileButtons(in: tile).filter { $0.imagePosition == .imageOnly }
        try #require(buttons.indices.contains(corner))
        let button = buttons[corner]
        let center = grid.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
        var drops: [LauncherGridView.Drop] = []
        grid.onDrop = { _, drop in drops.append(drop) }
        sendLauncherDrag(window: window, grid: grid, from: center,
                         to: NSPoint(x: center.x, y: center.y + grid.rootGridMetrics.cell))
        grid.cancelDrag()
        try #require(drops.count == 1)
        #expect(drops[0].gridTarget == LauncherGridPoint(column: 2, row: 1))
    }
}

@MainActor
@Test func launcherImportRejectsUnrelatedJSONAndBacksUpLayoutBeforeReplacing() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = LauncherLayoutStore(directory: root)
    let original = LauncherLayout(items: [.app(LauncherApplication(launcherEntry("Original")))])
    try store.save(original)
    for data in [Data("{}".utf8), try JSONEncoder().encode(Settings()),
                 Data(#"{"version":1,"items":[]}"#.utf8)] {
        #expect(throws: (any Error).self) { try LauncherLayoutStore.decode(data) }
    }
    #expect(store.layout == original)
    let replacement = LauncherLayout()
    let decoded = try LauncherLayoutStore.decode(JSONEncoder().encode(replacement))
    try store.save(decoded, backingUpCurrent: true)
    #expect(LauncherLayoutStore(directory: root).layout == replacement)
    let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.contains("before-import-") }
    try #require(backups.count == 1)
    #expect(try LauncherLayoutStore.decode(Data(contentsOf: backups[0])) == original)
}

@MainActor
@Test func oversizedGridCoordinatesRecoverWithoutDiscardingItemsOrValidPositions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let apps = ["Valid", "Row", "Column"].map { LauncherApplication(launcherEntry($0)) }
    let valid = LauncherGridPoint(column: 2, row: 1)
    let layout = LauncherLayout(items: apps.map(LauncherItem.app), gridColumns: Int.max, positions: [
        apps[0].id: valid,
        apps[1].id: LauncherGridPoint(column: 0, row: Int.max),
        apps[2].id: LauncherGridPoint(column: Int.max, row: 0)
    ])
    let recovered = try LauncherLayoutStore.decode(JSONEncoder().encode(layout))
    #expect(recovered.items == layout.items)
    #expect(recovered.positions == [apps[0].id: valid])
    #expect(recovered.gridColumns == nil)
    let placements = LauncherGridSolver.resolvePlacements(
        items: layout.items, positions: layout.positions, savedColumns: layout.gridColumns, columns: 5)
    #expect(placements.count == 3)
    #expect(Set(placements.map { LauncherGridPoint(column: $0.column, row: $0.row) }).count == 3)
    let store = LauncherLayoutStore(directory: root)
    try store.save(layout)
    #expect(store.layout == recovered)
    #expect(LauncherLayoutStore(directory: root).layout == recovered)
}

@MainActor
@Test func cancelDragRestoresDynamicallyExpandedCanvasHeight() async throws {
    let entries = ["A", "B", "C"].map { launcherEntry($0, bundleID: "test.cancelheight.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let items: [LauncherItem] = apps.map(LauncherItem.app)

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 220),
        styleMask: .borderless,
        backing: .buffered,
        defer: false)
    let grid = LauncherGridView(frame: NSRect(x: 0, y: 0, width: 520, height: 220))
    window.contentView?.addSubview(grid)
    grid.configure(items: items, catalog: entries, folderID: nil, width: 520, height: 220)
    window.orderFront(nil)
    defer { window.orderOut(nil) }

    let initialHeight = grid.frame.height
    let tileA = try #require(grid.subviews.first)
    let winStart = grid.convert(NSPoint(x: tileA.frame.midX, y: tileA.frame.midY), to: nil)
    let winFarDown = grid.convert(NSPoint(x: tileA.frame.midX, y: initialHeight + 280), to: nil)

    let down = NSEvent.mouseEvent(
        with: .leftMouseDown, location: winStart, modifierFlags: [],
        timestamp: 1, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    let drag = NSEvent.mouseEvent(
        with: .leftMouseDragged, location: winFarDown, modifierFlags: [],
        timestamp: 2, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    window.sendEvent(down)
    window.sendEvent(drag)

    // Wait for the 120ms live reflow debounce to expand the canvas height downward.
    try await Task.sleep(for: .milliseconds(220))
    #expect(grid.frame.height > initialHeight)

    grid.cancelDrag()
    #expect(abs(grid.frame.height - initialHeight) < 0.5)
}

@Test func oneUIFolderPopupLayoutAdaptsColumnsHeightCapAndInPlaceClamping() {
    // Elastic columns by app count on a wide desktop (740pt):
    // 0–3 → 3, 4–12 → 4, 13–24 → 5, 25+ → 6.
    let empty = LauncherGridView.folderPopupLayout(
        appCount: 0, sourceFrame: NSRect(x: 40, y: 300, width: 88, height: 88),
        containerWidth: 740, visibleOriginY: 0, visibleHeight: 600)
    #expect(empty.columns == 3)
    #expect(empty.rows == 1)
    #expect(!empty.needsScroll)
    #expect(empty.frame.height < 160) // No artificial 160pt floor.

    let small = LauncherGridView.folderPopupLayout(
        appCount: 3, sourceFrame: NSRect(x: 40, y: 300, width: 88, height: 88),
        containerWidth: 740, visibleOriginY: 0, visibleHeight: 600)
    #expect(small.columns == 3)
    #expect(small.rows == 1)

    let four = LauncherGridView.folderPopupLayout(
        appCount: 4, sourceFrame: NSRect(x: 40, y: 420, width: 182, height: 182),
        containerWidth: 740, visibleOriginY: 0, visibleHeight: 680)
    #expect(four.columns == 4)
    #expect(four.rows == 1)
    #expect(!four.needsScroll)
    // In-place anchoring: popup stays near the lower-left folder instead of jumping to y = 14!
    #expect(four.frame.minY > 300)
    #expect(four.frame.minX == 12)
    #expect(four.frame.maxY <= 680 - 14)

    let medium = LauncherGridView.folderPopupLayout(
        appCount: 18, sourceFrame: NSRect(x: 320, y: 260, width: 182, height: 182),
        containerWidth: 740, visibleOriginY: 0, visibleHeight: 680)
    #expect(medium.columns == 5)
    #expect(medium.rows == 4)

    // Oversized folder (39 apps): 6 columns, capped at 76% of visibleHeight, enables vertical scroll.
    let huge = LauncherGridView.folderPopupLayout(
        appCount: 39, sourceFrame: NSRect(x: 460, y: 350, width: 182, height: 182),
        containerWidth: 740, visibleOriginY: 120, visibleHeight: 600)
    #expect(huge.columns == 6)
    #expect(huge.rows == 7)
    #expect(huge.needsScroll)
    #expect(huge.frame.height <= floor(600 * 0.76))
    #expect(huge.frame.minY >= 120 + 14)
    #expect(huge.frame.maxY <= 120 + 600 - 14)

    // Narrow panel clamps 25+ apps down to fitting column count.
    let narrow = LauncherGridView.folderPopupLayout(
        appCount: 30, sourceFrame: NSRect(x: 100, y: 100, width: 88, height: 88),
        containerWidth: 380, visibleOriginY: 0, visibleHeight: 500)
    #expect(narrow.columns <= 3)
    #expect(narrow.frame.width <= 380 - 24)
}

@MainActor
@Test func oversizedFolderPopupScrollsInternallyWithoutStretchingDesktop() {
    let entries = (0..<39).map { launcherEntry("BigApp\($0)", bundleID: "test.big.\($0)") }
    let apps = entries.map(LauncherApplication.init)
    let smallFolder = LauncherFolder(title: "Small", style: .small1x1, apps: Array(apps.prefix(4)))
    let hugeFolder = LauncherFolder(title: "Huge", style: .large2x2, apps: apps)
    let items: [LauncherItem] = [.folder(smallFolder), .folder(hugeFolder)]

    let grid = LauncherGridView(frame: .zero)
    grid.configure(items: items, catalog: entries, folderID: nil, width: 740, height: 520)
    let desktopHeight = grid.frame.height

    // Opening small 4-app folder: compact non-scrolling popup.
    grid.configure(items: items, catalog: entries, folderID: smallFolder.id, width: 740, height: 520)
    #expect(!grid.hasScrollableFolderPopup)
    #expect(grid.currentFolderPopupFrame.width < 430)
    #expect(grid.frame.height == desktopHeight)

    // Opening 39-app folder: enables internal vertical scroll and never stretches desktop height.
    grid.configure(items: items, catalog: entries, folderID: hugeFolder.id, width: 740, height: 520)
    #expect(grid.hasScrollableFolderPopup)
    #expect(grid.currentFolderPopupFrame.height <= floor(520 * 0.76))
    #expect(grid.frame.height == desktopHeight)
}

@MainActor
@Test func largeAppLayoutCompatibleWithOldJSONAndFolderMembership() throws {
    let entry = launcherEntry("A")
    let app = LauncherApplication(entry)
    let old = LauncherLayout(items: [.app(app)])
    let oldData = try JSONEncoder().encode(old)
    #expect(!String(decoding: oldData, as: UTF8.self).contains("isLarge"))
    var layout = try LauncherLayoutStore.decode(oldData)
    #expect(layout.items[0].span.columns == 1)
    layout.setAppLarge(app.id, large: true)
    #expect(layout.items[0].span.columns == 2)
    #expect(layout.items[0].span.rows == 2)
    layout = try LauncherLayoutStore.decode(JSONEncoder().encode(layout))
    let folder = LauncherFolder(title: "Group", apps: [])
    layout.items.append(.folder(folder))
    let large = try #require(layout.applications.first)
    layout.moveApp(large, to: folder.id)
    #expect(layout.applications.first?.isLarge == nil)
    layout.dissolve(folder.id)
    #expect(layout.items[0].span.columns == 1)
}

@MainActor
@Test func densityChangeReusesStandardTilesAndFitsWidth() throws {
    let entries = (0..<12).map { launcherEntry("App\($0)") }
    let items = entries.map { LauncherItem.app(LauncherApplication($0)) }
    let grid = LauncherGridView(frame: .zero)
    grid.configure(items: items, catalog: entries, folderID: nil, width: 740, height: 380, density: .standard)
    let tile = try #require(grid.rootTileViews[items[0].id] as? LauncherGridButton)
    #expect(grid.currentColumns == 7)
    for density in LauncherGridDensity.allCases {
        grid.configure(items: items, catalog: entries, folderID: nil, width: 740, height: 380, density: density)
        #expect(grid.currentColumns == density.columns)
        #expect(grid.rootTileViews[items[0].id] === tile)
        #expect(tile.image?.size.width == density.iconSize)
        #expect(grid.rootTargets.allSatisfy { $0.frame.maxX <= 740 })
    }
    grid.configure(items: items, catalog: entries, folderID: nil, width: 340, height: 380, density: .compact)
    #expect(grid.currentColumns < 8)
    #expect(grid.rootTargets.allSatisfy { $0.frame.maxX <= 340 })
}

@MainActor
@Test func autoArrangeUndoRestoresOrderWithoutOverwritingLaterChanges() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = LauncherLayoutStore(directory: directory)
    let folder = LauncherFolder(title: "Zulu", apps: [])
    let app = LauncherApplication(launcherEntry("Alpha"))
    let initial = LauncherLayout(items: [.folder(folder), .app(app)])
    try store.save(initial)
    let controller = LauncherPanelController(catalog: AppCatalogService(scan: { _ in [] }),
        recents: RecentAppsService(persistence: Persistence(directory: directory)), layoutStore: store)
    controller.arrangeDesktop(.nameAscending)
    #expect(store.layout.items.first?.id == app.id)
    #expect(!controller.undoToast.isHidden)
    let undo = try #require(launcherTileButtons(in: controller.undoToast).first)
    undo.performClick(nil)
    #expect(store.layout == initial)
    controller.arrangeDesktop(.nameAscending)
    controller.editLayout { layout in
        var renamed = folder
        renamed.title = "Edited"
        layout.updateFolder(renamed)
    }
    #expect(controller.undoToast.isHidden)
    undo.performClick(nil)
    #expect(store.layout.items.contains { item in
        if case .folder(let value) = item { return value.title == "Edited" }
        return false
    })
}

@MainActor
@Test func largeAppDragPreviewMatchesTwoCellLandingAtRightEdge() throws {
    let entry = launcherEntry("Large")
    var app = LauncherApplication(entry)
    app.isLarge = true
    let grid = LauncherGridView(frame: NSRect(x: 0, y: 0, width: 740, height: 470))
    let window = NSWindow(contentRect: grid.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = grid
    grid.configure(items: [.app(app)], catalog: [entry], folderID: nil, width: 740, height: 470)
    let tile = try #require(grid.rootTileViews[app.id])
    let start = NSPoint(x: tile.frame.minX + 30, y: tile.frame.minY + 30)
    let end = NSPoint(x: 720, y: start.y)
    func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: grid.convert(point, to: nil),
            modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    grid.start(app.id, event: try event(.leftMouseDown, at: start))
    grid.drag(app.id, event: try event(.leftMouseDragged, at: end))
    defer { grid.cancelDrag() }
    let indicator = try #require(grid.indicator)
    #expect(indicator.frame.width == grid.rootGridMetrics.cell * 2 - grid.spacing)
    var drop: LauncherGridView.Drop?
    grid.onDrop = { _, result in drop = result }
    _ = grid.finish(app.id, event: try event(.leftMouseUp, at: end))
    let finalDrop = try #require(drop)
    let placement = try #require(finalDrop.solvedPlacements?.first)
    #expect(finalDrop.gridTarget?.column == placement.column)
    #expect(placement.column == grid.currentColumns - 2)
    #expect(placement.width == 2 && placement.height == 2)
}

@MainActor
@Test func launcherGridHoverIsMutuallyExclusiveAndClearsOnScrollAndTrackingRefresh() throws {
    let entries = ["Alpha", "Beta", "Gamma"].map { launcherEntry($0, bundleID: "test.hover.\($0)") }
    var largeApp = LauncherApplication(entries[2])
    largeApp.isLarge = true
    let items: [LauncherItem] = [
        .app(LauncherApplication(entries[0])),
        .app(LauncherApplication(entries[1])),
        .app(largeApp),
    ]

    let scrollView = LauncherDesktopScrollView(frame: NSRect(x: 0, y: 0, width: 740, height: 220))
    let grid = LauncherGridView(frame: NSRect(x: 0, y: 0, width: 740, height: 600))
    scrollView.onScroll = { [weak grid] in grid?.clearHoveredTile() }
    scrollView.documentView = grid
    grid.configure(items: items, catalog: entries, folderID: nil, width: 740, height: 600)

    let tileA = try #require(grid.rootTileViews[items[0].id] as? LauncherGridButton)
    let tileB = try #require(grid.rootTileViews[items[1].id] as? LauncherGridButton)
    let tileLarge = try #require(grid.rootTileViews[items[2].id] as? LauncherLargeAppTile)

    let dummyEvent = try #require(NSEvent.enterExitEvent(
        with: .mouseEntered,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        eventNumber: 0,
        trackingNumber: 0,
        userData: nil))

    // Entering tile B while tile A is hovered must clear tile A (single-hover invariant).
    tileA.mouseEntered(with: dummyEvent)
    #expect(tileA.isHovered)
    #expect(tileA.layer?.backgroundColor != NSColor.clear.cgColor)

    tileB.mouseEntered(with: dummyEvent)
    #expect(!tileA.isHovered)
    #expect(tileA.layer?.backgroundColor == NSColor.clear.cgColor)
    #expect(tileB.isHovered)

    // Scrolling the enclosing scroll view clears active hover immediately.
    scrollView.reflectScrolledClipView(scrollView.contentView)
    #expect(!tileB.isHovered)
    #expect(tileB.layer?.backgroundColor == NSColor.clear.cgColor)

    // Tracking area rebuild while detached/outside clears stale hover on both standard and large tiles.
    tileLarge.mouseEntered(with: dummyEvent)
    #expect(tileLarge.isHovered)
    tileLarge.updateTrackingAreas()
    #expect(!tileLarge.isHovered)
    #expect(tileLarge.layer?.backgroundColor == NSColor.clear.cgColor)
}

@MainActor
@Test func TH02InstalledDropPersists() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = LauncherLayoutStore(directory: directory)
    let folderA = LauncherFolder(title: "A", apps: [])
    let folderB = LauncherFolder(title: "B", apps: [])
    try store.save(LauncherLayout(items: [.folder(folderA), .folder(folderB)]))
    let controller = LauncherPanelController(
        catalog: AppCatalogService(scan: { _ in [] }),
        recents: RecentAppsService(persistence: Persistence(directory: directory)),
        layoutStore: store)
    let installedDrop = try #require(controller.grid.onDrop)
    installedDrop(folderB.id, .init(target: folderA.id, merge: false, after: false, outsideFolder: false, exactBefore: true))

    let reopened = LauncherLayoutStore(directory: directory).layout
    #expect(reopened.items.map(\.id) == [folderB.id, folderA.id])
    for item in reopened.items {
        guard case .folder(let folder) = item else {
            Issue.record("Expected empty folder")
            continue
        }
        #expect(folder.apps.isEmpty)
    }
}

@MainActor
@Test func TH03ConfirmedImport() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = LauncherLayoutStore(directory: directory)
    let folderA = LauncherFolder(title: "A", apps: [])
    let folderB = LauncherFolder(title: "B", apps: [])
    let folderC = LauncherFolder(title: "C", apps: [])
    let layoutA = LauncherLayout(items: [.folder(folderA)])
    let layoutB = LauncherLayout(items: [.folder(folderB)])
    let layoutC = LauncherLayout(items: [.folder(folderC)])
    try store.save(layoutA)

    let controller = LauncherPanelController(
        catalog: AppCatalogService(scan: { _ in [] }),
        recents: RecentAppsService(persistence: Persistence(directory: directory)),
        layoutStore: store)

    let decodedB = try LauncherLayoutStore.decode(JSONEncoder().encode(layoutB))
    controller.commitConfirmedDesktopImport(decodedB, parent: nil)

    #expect(LauncherLayoutStore(directory: directory).layout.items.map(\.id) == [folderB.id])
    let backups1 = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.contains("before-import-") }
    try #require(backups1.count == 1)
    let backup1Layout = try LauncherLayoutStore.decode(Data(contentsOf: backups1[0]))
    #expect(backup1Layout.items.map(\.id) == [folderA.id])

    let decodedC = try LauncherLayoutStore.decode(JSONEncoder().encode(layoutC))
    controller.commitConfirmedDesktopImport(decodedC, parent: nil)

    #expect(LauncherLayoutStore(directory: directory).layout.items.map(\.id) == [folderC.id])
    let backups2 = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.contains("before-import-") }
    try #require(backups2.count == 2)
    let backupIDs = try Set(backups2.map { url in
        try LauncherLayoutStore.decode(Data(contentsOf: url)).items.map(\.id)
    })
    #expect(backupIDs == Set([[folderA.id], [folderB.id]]))
}

@MainActor
@Test func TH14CorruptLayoutRecovery() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let layoutURL = directory.appendingPathComponent("launcher-layout.json")
    let corruptData = Data([0x7B, 0x22, 0x69, 0x74, 0x65, 0x6D, 0x73, 0x22, 0x3A, 0xFF, 0xFE])
    try corruptData.write(to: layoutURL)

    let firstStore = LauncherLayoutStore(directory: directory)
    #expect(firstStore.layout == LauncherLayout())
    let quarantined1 = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.contains(".invalid-") }
    try #require(quarantined1.count == 1)
    #expect(try Data(contentsOf: quarantined1[0]) == corruptData)

    let secondStore = LauncherLayoutStore(directory: directory)
    #expect(secondStore.layout == LauncherLayout())
    let quarantined2 = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.contains(".invalid-") }
    #expect(quarantined2.count == 1)

    let folder = LauncherFolder(title: "Recovered", apps: [])
    try secondStore.save(LauncherLayout(items: [.folder(folder)]))
    let reopened = LauncherLayoutStore(directory: directory)
    #expect(reopened.layout.items.map(\.id) == [folder.id])
    let quarantined3 = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.contains(".invalid-") }
    #expect(quarantined3 == quarantined1)
}

@MainActor
@Test func TH14InvalidReplacement() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = LauncherLayoutStore(directory: directory)
    let folderA = LauncherFolder(title: "A", apps: [])
    let validLayout = LauncherLayout(items: [.folder(folderA)])
    try store.save(validLayout)

    let layoutURL = directory.appendingPathComponent("launcher-layout.json")
    let originalBytes = try Data(contentsOf: layoutURL)
    let backupsBefore = try Set(
        FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("before-import-") }
            .map(\.lastPathComponent)
    )

    let dupID = UUID()
    let dup1 = LauncherFolder(id: dupID, title: "Dup1", apps: [])
    let dup2 = LauncherFolder(id: dupID, title: "Dup2", apps: [])
    let invalid = LauncherLayout(items: [.folder(dup1), .folder(dup2)])
    #expect(throws: (any Error).self) {
        try store.save(invalid, backingUpCurrent: true)
    }

    #expect(try Data(contentsOf: layoutURL) == originalBytes)
    #expect(store.layout == validLayout)
    let backupsAfter = try Set(
        FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("before-import-") }
            .map(\.lastPathComponent)
    )
    #expect(backupsAfter == backupsBefore)
}

private enum TH25PreviewMode: String, Sendable, CustomTestStringConvertible {
    case validPreview = "valid-preview"
    case stalePreviewUnknownID = "stale-preview-unknown-id"
    var testDescription: String { rawValue }
}

@MainActor
@Test(arguments: [TH25PreviewMode.validPreview, .stalePreviewUnknownID])
private func TH25PreviewCommit(_ mode: TH25PreviewMode) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("th25-\(mode.rawValue)-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }

    let folderA = LauncherFolder(title: "A", style: .small1x1, apps: [])
    let folderB = LauncherFolder(title: "B", style: .small1x1, apps: [])
    let initial = LauncherLayout(
        items: [.folder(folderA), .folder(folderB)],
        gridColumns: 4,
        positions: [
            folderA.id: LauncherGridPoint(column: 0, row: 0),
            folderB.id: LauncherGridPoint(column: 1, row: 0),
        ])
    let store = LauncherLayoutStore(directory: directory)
    try store.save(initial)

    let controller = LauncherPanelController(
        catalog: AppCatalogService(scan: { _ in [] }),
        recents: RecentAppsService(persistence: Persistence(directory: directory)),
        layoutStore: store)
    let installedDrop = try #require(controller.grid.onDrop)

    let phantomID = UUID()
    let secondPreviewID = (mode == .validPreview) ? folderB.id : phantomID
    let preview = [
        LauncherGridPlacement(id: folderA.id, column: 2, row: 0, width: 1, height: 1),
        LauncherGridPlacement(id: secondPreviewID, column: 1, row: 1, width: 1, height: 1),
    ]
    installedDrop(
        folderA.id,
        .init(
            target: nil,
            merge: false,
            after: false,
            outsideFolder: false,
            exactBefore: false,
            gridTarget: LauncherGridPoint(column: 2, row: 0),
            gridColumns: 4,
            solvedPlacements: preview))

    let reopened = LauncherLayoutStore(directory: directory).layout
    #expect(reopened.gridColumns == 4, "mode=\(mode.rawValue)")
    #expect(reopened.positions[folderA.id] == LauncherGridPoint(column: 2, row: 0), "mode=\(mode.rawValue)")
    switch mode {
    case .validPreview:
        #expect(reopened.positions[folderB.id] == LauncherGridPoint(column: 1, row: 1), "mode=\(mode.rawValue)")
        #expect(Set(reopened.items.map(\.id)) == Set([folderA.id, folderB.id]))
    case .stalePreviewUnknownID:
        #expect(reopened.positions[folderB.id] == LauncherGridPoint(column: 1, row: 0), "mode=\(mode.rawValue)")
        #expect(reopened.positions[phantomID] == nil, "mode=\(mode.rawValue)")
        #expect(!reopened.items.contains { $0.id == phantomID }, "mode=\(mode.rawValue)")
    }
}
