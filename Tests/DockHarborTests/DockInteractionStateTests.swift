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
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, pid: pid))
    #expect(toggled.isEmpty)
    #expect(cycled.count == 1 && cycled[0].0 == pid && cycled[0].1 == 1)
    #expect(opened.isEmpty)

    // 2. Grouped + frontmost + single-window -> MUST route to toggleWindow (minimize).
    reset()
    snapshot = .init(pid: pid, isActive: true)
    model.setWindows([pid: [w1Focused]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, pid: pid))
    #expect(toggled == [w1Focused])
    #expect(cycled.isEmpty)
    #expect(opened.isEmpty)

    // 3. Grouped + background + single-window -> toggles (raises); if toggle fails, falls back to openApplication.
    reset()
    snapshot = .init(pid: pid, isActive: false)
    toggleShouldSucceed = false
    model.setWindows([pid: [w2Normal]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: false, pid: pid))
    #expect(toggled == [w2Normal])
    #expect(opened == [appURL])

    // 4. Grouped + background + multi-window -> skips toggleWindow, brings app forward via open.
    reset()
    snapshot = .init(pid: pid, isActive: false)
    model.setWindows([pid: [w1Focused, w2Normal]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: false, pid: pid))
    #expect(toggled.isEmpty)
    #expect(cycled.isEmpty)
    #expect(opened == [appURL])

    // 5. Grouped + frontmost + multi-window ALL minimized -> visibleWindows == 0 -> reopens instead of cycling.
    reset()
    snapshot = .init(pid: pid, isActive: true)
    model.setWindows([pid: [w1Min, w2Min]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, pid: pid))
    #expect(toggled.isEmpty)
    #expect(cycled.isEmpty)
    #expect(opened == [appURL])

    // 6. Grouped + background + single minimized window -> toggleWindow deminiaturizes it.
    reset()
    snapshot = .init(pid: pid, isActive: false)
    model.setWindows([pid: [w1Min]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: false, pid: pid))
    #expect(toggled == [w1Min])
    #expect(opened.isEmpty)

    // 7. Grouped + hidden app + multi-window -> unhides before bringing forward.
    reset()
    snapshot = .init(pid: pid, isActive: false, isHidden: true)
    model.setWindows([pid: [w1Focused, w2Normal]])
    model.press(DockItem(kind: .app(ref), isRunning: true, isFrontmost: false, pid: pid))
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
    var mainCalls = 0
    let succeeded = WindowService.performAXRaiseOrMain(
        performRaise: { .success },
        setMain: { mainCalls += 1; return .success })
    #expect(succeeded == true)
    #expect(mainCalls == 0)

    var fallbackCalls = 0
    let unsupported = WindowService.performAXRaiseOrMain(
        performRaise: { .actionUnsupported },
        setMain: { fallbackCalls += 1; return .success })
    #expect(unsupported == false)
    #expect(fallbackCalls == 1)

    var failureCalls = 0
    let failed = WindowService.performAXRaiseOrMain(
        performRaise: { .failure },
        setMain: { failureCalls += 1; return .cannotComplete })
    #expect(failed == false)
    #expect(failureCalls == 1)
}
