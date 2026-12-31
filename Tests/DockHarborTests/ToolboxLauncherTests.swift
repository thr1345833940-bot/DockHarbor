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
