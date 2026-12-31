import AppKit
import Foundation
import Testing
import HarborToolboxKit
@testable import DockHarbor

@MainActor
@Test func toolboxTabPreservesDesktopAndListAndOwnsSearchAndPinState() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let toolbox = HarborToolboxController(root: directory)
    let store = LauncherLayoutStore(directory: directory)
    let controller = LauncherPanelController(catalog: AppCatalogService(scan: { _ in [] }),
        recents: RecentAppsService(persistence: Persistence(directory: directory)),
        layoutStore: store, toolbox: toolbox)
    #expect(controller.tabs.segmentCount == 3)
    #expect(controller.page == .desktop)

    controller.tabs.selectedSegment = 2
    controller.tabChanged()
    #expect(controller.page == .toolbox)
    #expect(controller.scrollView.isHidden)
    #expect(controller.filterBar.isHidden)
    #expect(controller.powerBar.isHidden)
    #expect(controller.shouldDismissOnResignKey)

    // Simulate visible toolbox without putting any window onto the user's desktop.
    toolbox.setPanelVisible(true)
    toolbox.setPinned(true)
    #expect(!controller.shouldDismissOnResignKey)
    #expect(controller.panel.level == .floating)
    controller.searchField.stringValue = "example"
    // The real delegate checks that Enter in this page cannot activate a hidden app row.
    let consumed = controller.control(controller.searchField, textView: NSTextView(),
                                      doCommandBy: #selector(NSResponder.insertNewline(_:)))
    #expect(consumed)
    toolbox.query = "example"
    #expect(controller.handleToolboxEscape(searchFocused: false))
    #expect(controller.searchField.stringValue == "example")
    #expect(controller.handleToolboxEscape(searchFocused: true))
    #expect(controller.searchField.stringValue.isEmpty)
    #expect(toolbox.query.isEmpty)
    #expect(controller.handleToolboxEscape(searchFocused: true))
    #expect(toolbox.isPinned)
    toolbox.setPanelVisible(false)
    #expect(!toolbox.isPinned)
    #expect(controller.panel.level == .popUpMenu)

    controller.tabs.selectedSegment = 1
    controller.tabChanged()
    #expect(controller.page == .allApps)
    #expect(!controller.scrollView.isHidden)
    controller.tabs.selectedSegment = 0
    controller.tabChanged()
    #expect(controller.page == .desktop)
    #expect(!controller.filterBar.isHidden)
    #expect(controller.searchField.stringValue.isEmpty)
    await withCheckedContinuation { continuation in
        toolbox.shutdown { continuation.resume() }
    }
}

@MainActor
@Test func launcherNarrowHeaderAndPinAcrossPages() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let toolbox = HarborToolboxController(root: directory)
    let controller = LauncherPanelController(catalog: AppCatalogService(scan: { _ in [] }),
        recents: RecentAppsService(persistence: Persistence(directory: directory)),
        layoutStore: LauncherLayoutStore(directory: directory), toolbox: toolbox)
    // Keep the test's geometry local to this controller.
    controller.rememberedSize = NSSize(width: 340, height: 300)
    controller.persistedSize = controller.rememberedSize
    controller.reload()
    controller.panel.contentView?.layoutSubtreeIfNeeded()
    let bounds = try #require(controller.panel.contentView?.bounds)
    #expect(controller.filterBar.frame.maxX <= bounds.maxX)
    #expect(controller.tabs.frame.minY >= controller.filterBar.frame.maxY)
    controller.panel.orderFront(nil)
    defer { controller.close() }
    controller.setPinned(true)
    for segment in [2, 1, 0] {
        controller.tabs.selectedSegment = segment
        controller.tabChanged()
        #expect(controller.isPinned)
        #expect(!controller.shouldDismissOnResignKey)
        #expect(controller.panel.level == .floating)
        #expect(toolbox.isPinned == (segment == 2))
    }
    controller.close()
    #expect(!controller.isPinned)
    #expect(!toolbox.isPinned)
    #expect(controller.panel.level == .popUpMenu)
    await withCheckedContinuation { continuation in toolbox.shutdown { continuation.resume() } }
}

@MainActor
@Test func toolboxFilterStacksAtNarrowWidthsAndRetainsSelectionAcrossTabs() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let toolbox = HarborToolboxController(root: directory)
    let controller = LauncherPanelController(catalog: AppCatalogService(scan: { _ in [] }),
        recents: RecentAppsService(persistence: Persistence(directory: directory)),
        layoutStore: LauncherLayoutStore(directory: directory), toolbox: toolbox)
    // Model longer translated tab names at the supported minimum panel width.
    controller.tabs.setLabel("Desktop view", forSegment: 0)
    controller.tabs.setLabel("All applications", forSegment: 1)
    controller.tabs.setLabel("Toolbox", forSegment: 2)
    controller.rememberedSize = NSSize(width: 340, height: 300)
    controller.persistedSize = controller.rememberedSize
    controller.tabs.selectedSegment = 2
    controller.tabChanged()
    controller.panel.contentView?.layoutSubtreeIfNeeded()
    let bounds = try #require(controller.panel.contentView?.bounds)
    #expect(!controller.toolboxFilterBar.isHidden)
    #expect(controller.tabs.frame.minY >= controller.toolboxFilterBar.frame.maxY)
    #expect(controller.toolboxFilterBar.frame.maxX <= bounds.maxX)
    controller.toolboxFilterButtons[1].button.performClick(nil)
    #expect(toolbox.runningOnly)
    #expect(controller.toolboxFilterButtons[1].button.isSelectedPill)

    for segment in [0, 1] {
        controller.tabs.selectedSegment = segment
        controller.tabChanged()
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.toolboxFilterBar.isHidden)
    }
    controller.rememberedSize = NSSize(width: 740, height: 624)
    controller.tabs.selectedSegment = 2
    controller.tabChanged()
    controller.panel.contentView?.layoutSubtreeIfNeeded()
    #expect(controller.toolboxFilterBar.frame.minX >= controller.tabs.frame.maxX)
    #expect(abs(controller.toolboxFilterBar.frame.midY - controller.tabs.frame.midY) < 1)
    #expect(controller.toolboxFilterButtons[1].button.isSelectedPill)
    await withCheckedContinuation { continuation in toolbox.shutdown { continuation.resume() } }
}

@MainActor
@Test func launcherContentViewportStaysVisibleWithToolboxAndTallPanel() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let toolbox = HarborToolboxController(root: directory)
    let store = LauncherLayoutStore(directory: directory)
    let entries = (1...71).map { CatalogEntry(url: URL(fileURLWithPath: "/Applications/Fixture\($0).app"), name: "Fixture \($0)") }
    let items = entries.map { LauncherItem.app(LauncherApplication($0)) }
    try store.save(LauncherLayout(items: items))
    let controller = LauncherPanelController(catalog: AppCatalogService(scan: { _ in entries }),
        recents: RecentAppsService(persistence: Persistence(directory: directory)),
        layoutStore: store, toolbox: toolbox)
    controller.anchorScreen = NSScreen.screens.max(by: { $0.visibleFrame.height < $1.visibleFrame.height })
    controller.rememberedSize = NSSize(width: 740, height: 1052)
    controller.persistedSize = controller.rememberedSize
    for segment in [0, 1, 2, 0] {
        controller.tabs.selectedSegment = segment
        controller.tabChanged()
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        let dividers = controller.panel.contentView?.subviews.compactMap { $0 as? LauncherHairlineView } ?? []
        #expect(dividers.count == 2)
        #expect(dividers.allSatisfy { abs($0.frame.height - 1) < 0.01 })
        if segment != 2 {
            let viewportHeight = controller.scrollView.frame.height
            #expect(viewportHeight > controller.panel.frame.height - 220,
                    "Visible scroll viewport must occupy the content area, got \(viewportHeight)")
            #expect(controller.scrollView.contentSize.height > 0)
        }
        if segment == 0 {
            #expect(controller.grid.rootTileViews.count == items.count)
            #expect(controller.grid.rootTileViews.values.contains {
                controller.grid.visibleRect.intersects($0.frame)
            })
        }
    }
    await withCheckedContinuation { continuation in toolbox.shutdown { continuation.resume() } }
}
