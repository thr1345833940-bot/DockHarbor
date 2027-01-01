import AppKit
import Foundation
import Testing
@testable import DockHarbor

@MainActor
private func makeIsolatedModel(separateWindows: Bool) -> (DockModel, RunningAppsService, URL) {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("dockharbor-interaction-\(UUID().uuidString)")
    var settings = Settings()
    settings.separateWindows = separateWindows
    let persistence = Persistence(directory: dir)
    let running = RunningAppsService()
    let model = DockModel(persistence: persistence, running: running, settings: settings)
    model.hasWindowInformation = { true }
    return (model, running, dir)
}

@MainActor
@Test func groupedClickDecisionMatrixCoversSingleMultiFrontmostBackgroundAndMinimised() {
    let (model, running, dir) = makeIsolatedModel(separateWindows: false)
    defer {
        running.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    let pid: pid_t = 42_001
    let appURL = URL(fileURLWithPath: "/Applications/Example.app")
    let ref = AppRef(bundleID: "com.example.matrix", url: appURL, name: "Example")

    var snapshot: DockModel.AppActivationSnapshot?
    var toggled: [DockHarbor.WindowRef] = []
    var cycled: [(pid_t, Int)] = []
    var opened: [URL] = []
    var unhidden: [pid_t] = []
    var toggleShouldSucceed = true

    model.appStateOverride = { _, _ in snapshot }
    model.openURLOverride = { opened.append($0) }
    model.unhideOverride = { unhidden.append($0) }
    model.toggleWindow = { w in toggled.append(w); return toggleShouldSucceed }
    model.cycleWindows = { p, step in cycled.append((p, step)); return true }

    func reset() {
        toggled.removeAll()
        cycled.removeAll()
        opened.removeAll()
        unhidden.removeAll()
        toggleShouldSucceed = true
    }

    let w1Focused = DockHarbor.WindowRef(pid: pid, title: "W1", isMinimized: false, isFocused: true, stableID: 1)
    let w2Normal = DockHarbor.WindowRef(pid: pid, title: "W2", isMinimized: false, isFocused: false, stableID: 2)
    let w1Min = DockHarbor.WindowRef(pid: pid, title: "W1", isMinimized: true, isFocused: false, stableID: 1)
    let w2Min = DockHarbor.WindowRef(pid: pid, title: "W2", isMinimized: true, isFocused: false, stableID: 2)

    // 1. Grouped + frontmost + multi-window -> MUST cycle windows, NEVER minimize via toggleWindow.
    reset()
    snapshot = .init(pid: pid, isActive: true)
    model.setWindows([pid: [w1Focused, w2Normal]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, windowCount: 2, pid: pid))
    #expect(toggled.isEmpty)
    #expect(cycled.count == 1 && cycled[0].0 == pid && cycled[0].1 == 1)
    #expect(opened.isEmpty)

    // 2. Grouped + frontmost + single-window -> MUST route to toggleWindow (minimize).
    reset()
    snapshot = .init(pid: pid, isActive: true)
    model.setWindows([pid: [w1Focused]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, windowCount: 1, pid: pid))
    #expect(toggled == [w1Focused])
    #expect(cycled.isEmpty)
    #expect(opened.isEmpty)

    // 3. Grouped + background + single-window -> toggles (raises); if toggle fails, falls back to openApplication.
    reset()
    snapshot = .init(pid: pid, isActive: false)
    toggleShouldSucceed = false
    model.setWindows([pid: [w2Normal]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: false, windowCount: 1, pid: pid))
    #expect(toggled == [w2Normal])
    #expect(opened == [appURL])

    // 4. Grouped + background + multi-window -> skips toggleWindow, brings app forward via open.
    reset()
    snapshot = .init(pid: pid, isActive: false)
    model.setWindows([pid: [w1Focused, w2Normal]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: false, windowCount: 2, pid: pid))
    #expect(toggled.isEmpty)
    #expect(cycled.isEmpty)
    #expect(opened == [appURL])

    // 5. Grouped + frontmost + multi-window ALL minimized -> visibleWindows == 0 -> reopens instead of cycling.
    reset()
    snapshot = .init(pid: pid, isActive: true)
    model.setWindows([pid: [w1Min, w2Min]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, windowCount: 2, pid: pid))
    #expect(toggled.isEmpty)
    #expect(cycled.isEmpty)
    #expect(opened == [appURL])

    // 6. Grouped + background + single minimized window -> toggleWindow deminiaturizes it.
    reset()
    snapshot = .init(pid: pid, isActive: false)
    model.setWindows([pid: [w1Min]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: false, windowCount: 1, pid: pid))
    #expect(toggled == [w1Min])
    #expect(opened.isEmpty)

    // 7. Grouped + hidden app + multi-window -> unhides before bringing forward.
    reset()
    snapshot = .init(pid: pid, isActive: false, isHidden: true)
    model.setWindows([pid: [w1Focused, w2Normal]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: false, windowCount: 2, pid: pid))
    #expect(unhidden == [pid])
    #expect(opened == [appURL])

    // 8. Not running app -> launches via open.
    reset()
    snapshot = nil
    model.setWindows([:])
    model.press(DockItem(kind: .app(ref), isRunning: false))
    #expect(opened == [appURL])
}

@MainActor
@Test func separateWindowButtonMatrixHandlesToggleFallbackHiddenAndUnreachable() {
    let (model, running, dir) = makeIsolatedModel(separateWindows: true)
    defer {
        running.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    let pid: pid_t = 42_002
    let appURL = URL(fileURLWithPath: "/Applications/Ghostty.app")
    let ref = AppRef(bundleID: "com.mitchellh.ghostty", url: appURL, name: "Ghostty")

    var snapshot: DockModel.AppActivationSnapshot? = .init(pid: pid, isActive: false, isHidden: true)
    var toggled: [DockHarbor.WindowRef] = []
    var opened: [URL] = []
    var unhidden: [pid_t] = []
    var toggleResult = true

    model.appStateOverride = { _, _ in snapshot }
    model.openURLOverride = { opened.append($0) }
    model.unhideOverride = { unhidden.append($0) }
    model.toggleWindow = { w in toggled.append(w); return toggleResult }

    // 1. Reachable window + toggle succeeds -> handled directly without fallback open.
    let reachable = DockHarbor.WindowRef(pid: pid, title: "Terminal", isMinimized: false, isFocused: false, stableID: 10)
    model.press(DockItem(kind: .window(ref, reachable), isRunning: true, pid: pid))
    #expect(toggled == [reachable])
    #expect(opened.isEmpty)

    // 2. Reachable window + toggle returns false (e.g. non-standard AX window) -> unhides & opens app.
    toggled.removeAll()
    opened.removeAll()
    unhidden.removeAll()
    toggleResult = false
    model.press(DockItem(kind: .window(ref, reachable), isRunning: true, pid: pid))
    #expect(toggled == [reachable])
    #expect(unhidden == [pid])
    #expect(opened == [appURL])

    // 3. Unreachable window (off-space placeholder with no stableID) -> skips toggle, activates app.
    toggled.removeAll()
    opened.removeAll()
    unhidden.removeAll()
    snapshot = .init(pid: pid, isActive: false, isHidden: false)
    let unreachable = DockHarbor.WindowRef(
        pid: pid, title: "OffSpace", isMinimized: false, isOffSpace: true, isReachable: false, stableID: nil)
    model.press(DockItem(kind: .window(ref, unreachable), isRunning: true, pid: pid))
    #expect(toggled.isEmpty)
    #expect(opened == [appURL])
}

@Test func axRaiseFailureFallsBackToAXMainAttributeForSameProcessSwitching() {
    for (raiseResult, mainResult) in [
        (AXError.success, AXError.success),
        (.actionUnsupported, .success),
        (.failure, .cannotComplete)
    ] {
        var mainCalls = 0
        var foregroundRequests: [Bool] = []
        let handled = WindowService.performWindowActivation(
            performRaise: { raiseResult },
            setMain: { mainCalls += 1; return mainResult },
            bringForward: { foregroundRequests.append($0) })
        #expect(handled)
        #expect(mainCalls == (raiseResult == .success ? 0 : 1))
        #expect(foregroundRequests == [raiseResult == .success])
    }
}

@MainActor
@Test func doubleAXFailureStillHandlesWindowPressWithoutAnotherOpenRequest() {
    let (model, running, dir) = makeIsolatedModel(separateWindows: true)
    defer {
        running.stop()
        try? FileManager.default.removeItem(at: dir)
    }
    let pid: pid_t = 42_003
    let ref = AppRef(bundleID: "test.custom-chrome", url: URL(fileURLWithPath: "/Applications/Example.app"), name: "Example")
    let window = DockHarbor.WindowRef(pid: pid, title: "Custom", isMinimized: false, stableID: 7)
    var opened: [URL] = []
    var frontRequests: [Bool] = []
    var mainCalls = 0
    model.appStateOverride = { _, _ in .init(pid: pid, isActive: false) }
    model.openURLOverride = { opened.append($0) }
    model.toggleWindow = { target in
        #expect(target == window)
        return WindowService.performWindowActivation(
            performRaise: { .actionUnsupported },
            setMain: { mainCalls += 1; return .cannotComplete },
            bringForward: { frontRequests.append($0) })
    }
    model.press(DockItem(kind: .window(ref, window), isRunning: true, windowCount: 1, pid: pid))
    #expect(mainCalls == 1)
    #expect(frontRequests == [false])
    #expect(opened.isEmpty)
}

@MainActor
@Test func groupedAppWithAnUnreachableFullScreenWindowNeverTogglesItsOnlyReachableWindow() {
    let (model, running, dir) = makeIsolatedModel(separateWindows: false)
    defer {
        running.stop()
        try? FileManager.default.removeItem(at: dir)
    }
    let pid: pid_t = 42_004
    let ref = AppRef(bundleID: "test.offspace", url: URL(fileURLWithPath: "/Applications/Example.app"), name: "Example")
    let focused = DockHarbor.WindowRef(pid: pid, title: "Visible", isMinimized: false, isFocused: true, stableID: 1)
    var toggles = 0
    var cycles = 0
    var reopens: [URL] = []
    var processActivations: [Bool] = []
    model.appStateOverride = { _, _ in .init(pid: pid, isActive: true) }
    model.toggleWindow = { _ in toggles += 1; return true }
    model.cycleWindows = { _, _ in cycles += 1; return false }
    model.activateProcessOverride = { targetPID, yielding in
        #expect(targetPID == pid)
        processActivations.append(yielding)
    }
    model.openURLOverride = { reopens.append($0) }
    model.setWindows([pid: [focused]])
    model.setOffSpaceWindows([pid: 1])
    let item = DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, windowCount: 2, pid: pid)
    model.press(item)
    #expect(toggles == 0)
    #expect(cycles == 1)
    #expect(processActivations == [false])
    #expect(reopens.isEmpty)

    // A stale cell may still have the old count, but the current Space count also guards it.
    var stale = item
    stale.windowCount = 1
    model.press(stale)
    #expect(toggles == 0)
    #expect(cycles == 2)
}

@MainActor
@Test func explicitSecondAppCopyUsesProcessActivationForAppAndWindowFallback() {
    let (model, running, dir) = makeIsolatedModel(separateWindows: false)
    defer {
        running.stop()
        try? FileManager.default.removeItem(at: dir)
    }
    let pid: pid_t = 42_005
    let ref = AppRef(bundleID: "test.multiple-copies", url: URL(fileURLWithPath: "/Applications/Example.app"), name: "Example")
    var activationPIDs: [pid_t] = []
    var opens: [URL] = []
    model.appStateOverride = { _, instance in
        #expect(instance == pid)
        return .init(pid: pid, isActive: false)
    }
    model.activateProcessOverride = { targetPID, yielding in
        #expect(yielding)
        activationPIDs.append(targetPID)
    }
    model.openURLOverride = { opens.append($0) }
    let item = DockItem(kind: .app(ref), isRunning: true, windowCount: 2, pid: pid, instance: pid)
    model.press(item)
    let window = DockHarbor.WindowRef(pid: pid, title: "Copy", isMinimized: false, stableID: 8)
    let windowItem = DockItem(kind: .window(ref, window), isRunning: true, windowCount: 1, pid: pid, instance: pid)
    model.toggleWindow = { _ in false }
    model.raiseWindow = { _ in false }
    model.press(windowItem)
    model.activate(windowItem)
    #expect(activationPIDs == [pid, pid, pid])
    #expect(opens.isEmpty)
}

@Test func TH07DisplayIndex() {
    let appA = DockItem(kind: .app(AppRef(bundleID: "test.a", url: URL(fileURLWithPath: "/Applications/A.app"), name: "A")))
    let appB = DockItem(kind: .app(AppRef(bundleID: "test.b", url: URL(fileURLWithPath: "/Applications/B.app"), name: "B")))
    let appC = DockItem(kind: .app(AppRef(bundleID: "test.c", url: URL(fileURLWithPath: "/Applications/C.app"), name: "C")))
    let all = [appA, appB, appC]
    let visible = [appB, appC]

    #expect(BarReorder.index(0, visible: visible, all: all) == 1)
    #expect(BarReorder.index(1, visible: visible, all: all) == 2)
    #expect(BarReorder.index(2, visible: visible, all: all) == 3)

    let ref = AppRef(bundleID: "test.group", url: URL(fileURLWithPath: "/Applications/G.app"), name: "G")
    let w1 = DockHarbor.WindowRef(pid: 901, title: "First", isMinimized: false, stableID: 11)
    let w2 = DockHarbor.WindowRef(pid: 901, title: "Second", isMinimized: false, stableID: 12)
    let winItem1 = DockItem(kind: .window(ref, w1), isRunning: true, pid: 901)
    let winItem2 = DockItem(kind: .window(ref, w2), isRunning: true, pid: 901)
    let grouped = DockItem(kind: .app(ref), isRunning: true, pid: 901, groupedWindows: [w1, w2])
    let groupedAll = [appA, winItem1, winItem2]
    #expect(BarReorder.index(0, visible: [grouped], all: groupedAll) == 1)

    let missing = DockItem(kind: .app(AppRef(bundleID: "test.missing", url: URL(fileURLWithPath: "/Applications/M.app"), name: "M")))
    #expect(BarReorder.index(0, visible: [missing], all: all) == 3)
}

@Test func TH07ManualBeforeMove() {
    let appA = DockItem(kind: .app(AppRef(bundleID: "test.a", url: URL(fileURLWithPath: "/Applications/A.app"), name: "A")))
    let appB = DockItem(kind: .app(AppRef(bundleID: "test.b", url: URL(fileURLWithPath: "/Applications/B.app"), name: "B")))
    let appC = DockItem(kind: .app(AppRef(bundleID: "test.c", url: URL(fileURLWithPath: "/Applications/C.app"), name: "C")))
    let all = [appA, appB, appC]
    let visible = [appB, appC]

    for (order, expectedOrder) in [
        (SortOrder.alphabetical, ["manual", "move"]),
        (SortOrder.launch, ["manual", "move"]),
        (SortOrder.manual, ["move"])
    ] {
        var events: [String] = []
        var movedTo: [Int] = []
        BarReorder.moveOrdinary(
            sortOrder: order,
            applyManual: { events.append("manual") },
            move: {
                events.append("move")
                movedTo.append(BarReorder.index(0, visible: visible, all: all))
            })
        #expect(events == expectedOrder, "order=\(order)")
        #expect(movedTo == [1], "order=\(order)")
    }
}
