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
private final class ManualDragClock {
    private(set) var nowMs: Int = 0
    private var nextSeq: Int = 0
    private var scheduled: [(dueMs: Int, seq: Int, work: DispatchWorkItem)] = []

    var nowDate: Date { Date(timeIntervalSinceReferenceDate: Double(nowMs) / 1000.0) }

    func install(on grid: LauncherGridView) {
        grid.dragNow = { [weak self] in self?.nowDate ?? Date(timeIntervalSinceReferenceDate: 0) }
        grid.scheduleDragWork = { [weak self] delay, work in
            guard let self else { return }
            let due = self.nowMs + Int((delay * 1000.0).rounded())
            self.nextSeq += 1
            self.scheduled.append((due, self.nextSeq, work))
        }
    }

    func advance(by ms: Int) {
        let target = nowMs + ms
        while let idx = scheduled.enumerated()
            .filter({ $0.element.dueMs <= target })
            .min(by: {
                if $0.element.dueMs != $1.element.dueMs { return $0.element.dueMs < $1.element.dueMs }
                return $0.element.seq < $1.element.seq
            })?.offset
        {
            let entry = scheduled.remove(at: idx)
            if entry.dueMs > nowMs { nowMs = entry.dueMs }
            if !entry.work.isCancelled {
                entry.work.perform()
            }
        }
        nowMs = target
    }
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
@Test func TH09FastDragReleaseBeforeDebounceAnimatesDisplacedLanding() throws {
    let entries = ["A", "B", "C"].map(dragTestEntry)
    let apps = entries.map(LauncherApplication.init)
    let items = apps.map(LauncherItem.app)
    let (window, grid) = makeDragHarness(items: items, catalog: entries)
    defer { window.orderOut(nil) }

    let clock = ManualDragClock()
    clock.install(on: grid)

    var drops: [(UUID, LauncherGridView.Drop)] = []
    grid.onDrop = { id, drop in drops.append((id, drop)) }

    let tileA = try #require(grid.subviews.first)
    let tileB = try #require(grid.subviews.count > 1 ? grid.subviews[1] : nil)
    let start = NSPoint(x: tileA.frame.midX, y: tileA.frame.midY)
    let edgeOfB = NSPoint(x: tileB.frame.minX + 6, y: tileB.frame.midY)

    sendMouse(.leftMouseDown, in: window, grid: grid, at: start, timestamp: 1)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: edgeOfB, timestamp: 1.02)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: edgeOfB, timestamp: 1.04)

    try #require(drops.count == 1)
    #expect(drops[0].0 == apps[0].id)
    #expect(!drops[0].1.merge)
    #expect(drops[0].1.gridTarget == LauncherGridPoint(column: 1, row: 0))
    #expect(grid.lastLandingUsedReflowAnimation)

    clock.advance(by: 400)
    #expect(drops.count == 1)
}

@MainActor
@Test func TH09MergeZoneShortDwellReflowsWhileSustainedDwellMerges() throws {
    let entries = ["A", "B", "C"].map(dragTestEntry)
    let apps = entries.map(LauncherApplication.init)
    let items = apps.map(LauncherItem.app)
    let (window, grid) = makeDragHarness(items: items, catalog: entries)
    defer { window.orderOut(nil) }

    let clock = ManualDragClock()
    clock.install(on: grid)

    var drops: [(UUID, LauncherGridView.Drop)] = []
    grid.onDrop = { id, drop in drops.append((id, drop)) }

    let tileA = try #require(grid.subviews.first)
    let tileB = try #require(grid.subviews.count > 1 ? grid.subviews[1] : nil)
    let start = NSPoint(x: tileA.frame.midX, y: tileA.frame.midY)
    let centerB = NSPoint(x: tileB.frame.midX, y: tileB.frame.midY)

    // 1. Short dwell (< 300ms) inside B's center merge zone: no merge, push-away with animation.
    sendMouse(.leftMouseDown, in: window, grid: grid, at: start, timestamp: 1)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: centerB, timestamp: 1.05)
    clock.advance(by: 100)
    #expect(!grid.isMergeArmedForTesting)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: centerB, timestamp: 1.15)

    try #require(drops.count == 1)
    #expect(!drops[0].1.merge)
    #expect(grid.lastLandingUsedReflowAnimation)

    // Advancing to 400ms after release must not fire a second drop or re-arm merge.
    clock.advance(by: 300)
    #expect(drops.count == 1)
    #expect(!grid.isMergeArmedForTesting)

    // 2. Dragging out of the merge zone cancels the old merge work so it cannot re-arm later.
    drops.removeAll()
    grid.configure(items: items, catalog: entries, folderID: nil, width: 520, height: 320)
    let midA = try #require(grid.subviews.first)
    let midB = try #require(grid.subviews.count > 1 ? grid.subviews[1] : nil)
    let midStart = NSPoint(x: midA.frame.midX, y: midA.frame.midY)
    let midCenterB = NSPoint(x: midB.frame.midX, y: midB.frame.midY)

    sendMouse(.leftMouseDown, in: window, grid: grid, at: midStart, timestamp: 1.5)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: midCenterB, timestamp: 1.55)
    clock.advance(by: 200)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: midStart, timestamp: 1.75)
    clock.advance(by: 200)
    #expect(!grid.isMergeArmedForTesting)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: midStart, timestamp: 1.95)
    #expect(drops.isEmpty)

    // 3. Sustained dwell: 299ms not armed, 300ms armed -> merges on release.
    drops.removeAll()
    grid.configure(items: items, catalog: entries, folderID: nil, width: 520, height: 320)
    let freshA = try #require(grid.subviews.first)
    let freshB = try #require(grid.subviews.count > 1 ? grid.subviews[1] : nil)
    let freshStart = NSPoint(x: freshA.frame.midX, y: freshA.frame.midY)
    let freshCenterB = NSPoint(x: freshB.frame.midX, y: freshB.frame.midY)

    sendMouse(.leftMouseDown, in: window, grid: grid, at: freshStart, timestamp: 2)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: freshCenterB, timestamp: 2.05)
    clock.advance(by: 299)
    #expect(!grid.isMergeArmedForTesting)
    clock.advance(by: 1)
    #expect(grid.isMergeArmedForTesting)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: freshCenterB, timestamp: 2.35)

    try #require(drops.count == 1)
    #expect(drops[0].0 == apps[0].id)
    #expect(drops[0].1.merge == true)
    #expect(drops[0].1.target == apps[1].id)
}

@MainActor
@Test func TH09PopupFolderDragOutCancelsBefore280msAndLatchesAfter280ms() throws {
    let entries = ["A", "B", "C", "D"].map(dragTestEntry)
    let apps = entries.map(LauncherApplication.init)
    let folder = LauncherFolder(title: "Group", style: .small1x1, apps: [apps[0], apps[1]])
    let items: [LauncherItem] = [.folder(folder), .app(apps[2]), .app(apps[3])]
    let (window, grid) = makeDragHarness(items: items, catalog: entries, folderID: folder.id, width: 640, height: 420)
    defer { window.orderOut(nil) }

    let clock = ManualDragClock()
    clock.install(on: grid)

    var drops: [(UUID, LauncherGridView.Drop)] = []
    grid.onDrop = { id, drop in drops.append((id, drop)) }

    let popupFrame = grid.currentFolderPopupFrame
    let insideAppPoint = NSPoint(x: popupFrame.minX + 56, y: popupFrame.minY + 38 + 48)
    let outsidePoint = NSPoint(x: popupFrame.maxX + 60, y: popupFrame.midY)

    // 1. Drag outside popup and release before 280ms -> cancels cleanly; advancing to 400ms must not fire drop.
    sendMouse(.leftMouseDown, in: window, grid: grid, at: insideAppPoint, timestamp: 1)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: outsidePoint, timestamp: 1.05)
    clock.advance(by: 150)
    #expect(!grid.isOutsideArmedForTesting)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: outsidePoint, timestamp: 1.20)
    #expect(drops.isEmpty)
    clock.advance(by: 250)
    #expect(drops.isEmpty)
    #expect(!grid.isOutsideArmedForTesting)

    // 2. Drag outside then back inside before 280ms -> cancels old outsideWork so it never arms later.
    sendMouse(.leftMouseDown, in: window, grid: grid, at: insideAppPoint, timestamp: 1.5)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: outsidePoint, timestamp: 1.55)
    clock.advance(by: 200)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: insideAppPoint, timestamp: 1.75)
    clock.advance(by: 200)
    #expect(!grid.isOutsideArmedForTesting)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: insideAppPoint, timestamp: 1.95)
    #expect(drops.isEmpty)

    // 3. Drag outside: 279ms not latched, 280ms latched; moving back over popup stays latched and drops outside.
    sendMouse(.leftMouseDown, in: window, grid: grid, at: insideAppPoint, timestamp: 2)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: outsidePoint, timestamp: 2.05)
    clock.advance(by: 279)
    #expect(!grid.isOutsideArmedForTesting)
    clock.advance(by: 1)
    #expect(grid.isOutsideArmedForTesting)

    let backOverPopup = NSPoint(x: popupFrame.midX, y: popupFrame.midY)
    sendMouse(.leftMouseDragged, in: window, grid: grid, at: backOverPopup, timestamp: 2.40)
    sendMouse(.leftMouseUp, in: window, grid: grid, at: backOverPopup, timestamp: 2.45)

    try #require(drops.count == 1)
    #expect(drops[0].1.outsideFolder == true)
    #expect(drops[0].1.gridTarget != nil)
}
