import AppKit
import Foundation
import Testing
@testable import DockHarbor

private func dragTestEntry(_ name: String) -> CatalogEntry {
    var entry = CatalogEntry(url: URL(fileURLWithPath: "/Applications/\(name).app"), name: name)
    entry.bundleID = "test.dragstate.\(name)"
    return entry
}

@MainActor
private func makeDragHarness(
    items: [LauncherItem],
    catalog: [CatalogEntry],
    folderID: UUID? = nil,
    width: CGFloat = 520,
    height: CGFloat = 320
) -> (NSWindow, LauncherGridView) {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: height),
        styleMask: .borderless,
        backing: .buffered,
        defer: false)
    let grid = LauncherGridView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    window.contentView?.addSubview(grid)
    grid.configure(items: items, catalog: catalog, folderID: folderID, width: width, height: height)
    window.orderFront(nil)
    return (window, grid)
}

@MainActor
private func sendMouse(
    _ type: NSEvent.EventType,
    in window: NSWindow,
    grid: LauncherGridView,
    at gridPoint: NSPoint,
    timestamp: TimeInterval
) {
    let winPt = grid.convert(gridPoint, to: nil)
    let event = NSEvent.mouseEvent(
        with: type, location: winPt, modifierFlags: [],
        timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    window.sendEvent(event)
}

@MainActor
@Test func fastDragReleaseBeforeDebounceAnimatesDisplacedLanding() throws {
    let entries = ["A", "B", "C"].map(dragTestEntry)
    let apps = entries.map(LauncherApplication.init)
    let items = apps.map(LauncherItem.app)
    let (window, grid) = makeDragHarness(items: items, catalog: entries)
    defer { window.orderOut(nil) }

    var drops: [(UUID, LauncherGridView.Drop)] = []
    grid.onDrop = { id, drop in drops.append((id, drop)) }

    let tileA = try #require(grid.subviews.first)
    let tileB = grid.subviews[1]
    // Drag A straight onto B's outer edge and release immediately (< 120ms debounce).
    let start = NSPoint(x: tileA.frame.midX, y: tileA.frame.midY)
    let edgeOfB = NSPoint(x: tileB.frame.minX + 6, y: tileB.frame.midY)

    sendMouse(.leftMouseDown, in: window, grid: grid, at: start, timestamp: 1)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: edgeOfB, timestamp: 1.02)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: edgeOfB, timestamp: 1.04)

    #expect(drops.count == 1)
    #expect(drops[0].0 == apps[0].id)
    #expect(!drops[0].1.merge)
    #expect(drops[0].1.gridTarget == LauncherGridPoint(column: 1, row: 0))
    #expect(grid.lastLandingUsedReflowAnimation)
}

@MainActor
@Test func mergeZoneShortDwellReflowsWhileSustainedDwellMerges() async throws {
    let entries = ["A", "B", "C"].map(dragTestEntry)
    let apps = entries.map(LauncherApplication.init)
    let items = apps.map(LauncherItem.app)
    let (window, grid) = makeDragHarness(items: items, catalog: entries)
    defer { window.orderOut(nil) }

    var drops: [(UUID, LauncherGridView.Drop)] = []
    grid.onDrop = { id, drop in drops.append((id, drop)) }

    let tileA = try #require(grid.subviews.first)
    let tileB = grid.subviews[1]
    let start = NSPoint(x: tileA.frame.midX, y: tileA.frame.midY)
    let centerB = NSPoint(x: tileB.frame.midX, y: tileB.frame.midY)

    // 1. Short dwell (< 300ms) inside B's center 50%×50% merge zone: must NOT merge, must push-away with animation.
    sendMouse(.leftMouseDown, in: window, grid: grid, at: start, timestamp: 1)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: centerB, timestamp: 1.05)
    #expect(!grid.isMergeArmedForTesting)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: centerB, timestamp: 1.08)

    #expect(drops.count == 1)
    #expect(!drops[0].1.merge)
    #expect(grid.lastLandingUsedReflowAnimation)

    // Reset layout cleanly and test sustained dwell (>= 300ms) in merge zone.
    drops.removeAll()
    grid.configure(items: items, catalog: entries, folderID: nil, width: 520, height: 320)
    let freshA = try #require(grid.subviews.first)
    let freshB = grid.subviews[1]
    let freshStart = NSPoint(x: freshA.frame.midX, y: freshA.frame.midY)
    let freshCenterB = NSPoint(x: freshB.frame.midX, y: freshB.frame.midY)

    sendMouse(.leftMouseDown, in: window, grid: grid, at: freshStart, timestamp: 2)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: freshCenterB, timestamp: 2.05)
    try await Task.sleep(for: .milliseconds(360))
    #expect(grid.isMergeArmedForTesting)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: freshCenterB, timestamp: 2.42)

    #expect(drops.count == 1)
    #expect(drops[0].0 == apps[0].id)
    #expect(drops[0].1.merge == true)
    #expect(drops[0].1.target == apps[1].id)
}

@MainActor
@Test func popupFolderDragOutCancelsBefore280msAndLatchesAfter280ms() async throws {
    let entries = ["A", "B", "C", "D"].map(dragTestEntry)
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Group", style: .small1x1, apps: [apps[0], apps[1]])
    let items: [LauncherItem] = [.folder(folder), .app(apps[2]), .app(apps[3])]
    let (window, grid) = makeDragHarness(items: items, catalog: entries, folderID: folder.id, width: 640, height: 420)
    defer { window.orderOut(nil) }

    var drops: [(UUID, LauncherGridView.Drop)] = []
    grid.onDrop = { id, drop in drops.append((id, drop)) }

    let popupFrame = grid.currentFolderPopupFrame
    // First app sits inside the popup below its 38pt header.
    let insideAppPoint = NSPoint(x: popupFrame.minX + 56, y: popupFrame.minY + 38 + 48)
    let outsidePoint = NSPoint(x: popupFrame.maxX + 60, y: popupFrame.midY)

    // 1. Drag outside popup and release BEFORE 280ms -> must cancel cleanly without dropping.
    sendMouse(.leftMouseDown, in: window, grid: grid, at: insideAppPoint, timestamp: 1)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: outsidePoint, timestamp: 1.05)
    #expect(!grid.isOutsideArmedForTesting)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: outsidePoint, timestamp: 1.10)
    #expect(drops.isEmpty)

    // 2. Drag outside popup, hold >= 280ms so `outsideArmed` latches, then move BACK over the
    //    old popup area and release -> must stay latched and drop onto the desktop!
    sendMouse(.leftMouseDown, in: window, grid: grid, at: insideAppPoint, timestamp: 2)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: outsidePoint, timestamp: 2.05)
    try await Task.sleep(for: .milliseconds(340))
    #expect(grid.isOutsideArmedForTesting)

    let backOverPopup = NSPoint(x: popupFrame.midX, y: popupFrame.midY)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: backOverPopup, timestamp: 2.40)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: backOverPopup, timestamp: 2.45)

    #expect(drops.count == 1)
    #expect(drops[0].1.outsideFolder == true)
    #expect(drops[0].1.gridTarget != nil)
}
