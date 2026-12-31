import AppKit
import Testing
@testable import DockHarbor

@Test func trailingSwapPreservesApplicationSortOrder() throws {
    var settings = Settings()
    settings.sortOrder = .alphabetical
    let overflow = DockItem(kind: .overflow)
    let trash = DockItem(kind: .trash(isEmpty: true))
    let items = [DockItem(kind: .appsMenu), overflow, trash, DockItem(kind: .clock)]
    let swapped = try #require(settings.reorderingTrailingItem(overflow, to: 3, in: items))
    #expect(!swapped.overflowBeforeTrash)
    #expect(swapped.sortOrder == settings.sortOrder)
    #expect(settings.reorderingTrailingItem(trash, to: 0, in: items) == nil)
    let restored = try #require(swapped.reorderingTrailingItem(trash, to: 3, in: [items[0], trash, overflow, items[3]]))
    #expect(restored.overflowBeforeTrash)
    #expect(restored.sortOrder == settings.sortOrder)
}

@MainActor
@Test func drawerFitsSafeAreaOnEveryEdge() {
    let visible = NSRect(x: 0, y: 0, width: 230, height: 190)
    for edge in [BarEdge.bottom, .left, .right] {
        let bar: NSRect = switch edge {
        case .bottom: NSRect(x: 0, y: 0, width: 230, height: 30)
        case .left: NSRect(x: 0, y: 0, width: 30, height: 190)
        case .right: NSRect(x: 200, y: 0, width: 30, height: 190)
        }
        let safe = LauncherPanelGeometry.safeArea(visible: visible, bar: bar, edge: edge, margin: 8, gap: 8)
        let frame = HiddenAppsPanelController.drawerFrame(safe: safe, anchor: bar, edge: edge,
            preferred: NSSize(width: 252, height: 280))
        #expect(safe.contains(frame))
        #expect(!frame.intersects(bar))
    }
}

@MainActor
@Test func mediumAppsMigrationPreservesFilesAndExplicitRepins() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let persistence = Persistence(directory: root)
    let folder = persistence.mediumAppsURL
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let link = folder.appendingPathComponent("Example.app")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../Example.app")
    let pin = try #require(PersistedItem.make(for: folder))
    let layoutURL = root.appendingPathComponent("layout.json")
    try Persistence.encode(Layout(version: 1, items: [pin])).write(to: layoutURL)
    #expect(persistence.loadInitialLayout().isEmpty)
    #expect(persistence.loadInitialLayout().isEmpty)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "../Example.app")
    persistence.saveLayout([pin])
    #expect(persistence.loadInitialLayout() == [pin])
}

@MainActor
@Test func hiddenTileSurvivesUnrelatedWindowAndBadgeChanges() {
    let app = AppRef(bundleID: "test.hidden", url: URL(fileURLWithPath: "/tmp/Hidden.app"), name: "Hidden")
    var item = DockItem(kind: .app(app))
    item.pid = 123
    let tile = HiddenAppTileView(frame: NSRect(x: 0, y: 0, width: 76, height: 74), item: item, icon: nil)
    item.badge = 9
    item.windowTitle = "Changed"
    item.needsAttention = true
    #expect(tile.canReuse(for: item))
    item.customName = "Renamed"
    #expect(!tile.canReuse(for: item))
    item.customName = nil
    item.pid = 124
    #expect(!tile.canReuse(for: item))
}
