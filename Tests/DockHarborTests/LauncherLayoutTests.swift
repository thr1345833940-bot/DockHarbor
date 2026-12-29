import Foundation
import Testing
@testable import DockHarbor

private func launcherEntry(_ name: String, root: String = "/Applications", bundleID: String? = nil) -> CatalogEntry {
    var entry = CatalogEntry(url: URL(fileURLWithPath: "\(root)/\(name).app"), name: name)
    entry.bundleID = bundleID
    return entry
}

@Test func mixedLauncherGridHasNoOverlapsAtDifferentWidths() {
    let apps = (0..<14).map { LauncherApplication(launcherEntry("App\($0)")) }
    var items = apps.map(LauncherItem.app)
    items.insert(.folder(LauncherFolder(title: "Large", style: .large3x2, apps: [])), at: 1)
    items.insert(.folder(LauncherFolder(title: "Medium", style: .large2x2, apps: [])), at: 4)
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
    let folder = LauncherFolder(title: "Example", style: .large3x2, apps: Array(apps.prefix(5)))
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
    let folder = LauncherFolder(title: "Group", style: .compact1x1, apps: Array(apps.prefix(2)))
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

@Test func folderDropOutsideRequiresArmedConfirmation() {
    #expect(!LauncherGridView.shouldDropOutsideFolder(folderOpen: true, pointInsideFolder: false, outsideArmed: false))
    #expect(LauncherGridView.shouldDropOutsideFolder(folderOpen: true, pointInsideFolder: false, outsideArmed: true))
    #expect(!LauncherGridView.shouldDropOutsideFolder(folderOpen: true, pointInsideFolder: true, outsideArmed: true))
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
