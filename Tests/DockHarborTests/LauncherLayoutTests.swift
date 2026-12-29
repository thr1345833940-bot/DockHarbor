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
