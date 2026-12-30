import AppKit
import Testing
@testable import DockHarbor

private func key(_ title: String, _ x: CGFloat = 0, _ y: CGFloat = 0) -> CycleKey {
    CycleKey(title: title, origin: CGPoint(x: x, y: y))
}

/// The step a click takes: where focus is now, and where the next click's focus lands.
private func cycle(_ keys: [CycleKey], from focused: Int) -> Int {
    let order = WindowService.cycleOrder(keys)
    let found = order.firstIndex(of: focused) ?? 0
    return order[(found + 1) % order.count]
}

/// The bug: the z-order `AXWindows` returns puts the window just raised at the head, so cycling by
/// it walked back and forth between two windows. Five clicks must visit five windows.
@Test func cyclingReachesEveryWindow() {
    let keys = [key("Alpha"), key("Bravo"), key("Charlie"), key("Delta"), key("Echo")]
    var visited: Set<Int> = [0]
    var current = 0
    for _ in 1..<keys.count {
        current = cycle(keys, from: current)
        visited.insert(current)
    }
    #expect(visited.count == keys.count)
    #expect(cycle(keys, from: current) == 0)
}

/// The order is a property of the windows, not of which one happens to be in front — so raising
/// one and asking again gives the same sequence rather than a new one.
@Test func theOrderDoesNotMoveWhenFocusDoes() {
    let keys = [key("Charlie"), key("Alpha"), key("Bravo")]
    #expect(WindowService.cycleOrder(keys) == [1, 2, 0])
    // The z-order after raising "Alpha": same windows, front-to-back order changed.
    let raised = [keys[1], keys[0], keys[2]]
    #expect(WindowService.cycleOrder(raised).map { raised[$0].title }
            == WindowService.cycleOrder(keys).map { keys[$0].title })
}

/// Windows sharing a title — several Finder windows, or the untitled ones — are ordered by where
/// they sit, which is the one thing about them that stays put while focus moves.
@Test func windowsSharingATitleAreSeparatedByPosition() {
    let keys = [key("Untitled", 900, 100), key("Untitled", 100, 400), key("Untitled", 100, 20)]
    #expect(WindowService.cycleOrder(keys) == [2, 1, 0])
    var visited: Set<Int> = [0]
    var current = 0
    for _ in 1..<keys.count {
        current = cycle(keys, from: current)
        visited.insert(current)
    }
    #expect(visited.count == keys.count)
}

/// Two windows in the same place with the same name cannot be told apart, and still have to come
/// out in some fixed order rather than whichever one `sorted` felt like putting first.
@Test func indistinguishableWindowsStillGetAFixedOrder() {
    let keys = [key("Window"), key("Window"), key("Window")]
    #expect(WindowService.cycleOrder(keys) == [0, 1, 2])
}

/// Titles sort the way the bar's window buttons do: by `localizedStandardCompare`, which reads
/// numbers as numbers.
@Test func titlesSortTheWayTheBarShowsThem() {
    let keys = [key("Note 10"), key("Note 2"), key("Note 1")]
    #expect(WindowService.cycleOrder(keys).map { keys[$0].title } == ["Note 1", "Note 2", "Note 10"])
}

/// Clicking a window button whose `toggleWindow` fails (stale title or timed-out app) must fall
/// back straight to activating the app instead of repeating the same AX resolution via `raiseWindow`.
@MainActor
@Test func failedWindowPressDoesNotRepeatRaiseResolution() {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("dockharbor-press-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let persistence = Persistence(directory: dir)
    let running = RunningAppsService()
    defer { running.stop() }
    let model = DockModel(persistence: persistence, running: running, settings: Settings())

    var toggleCalls = 0
    var raiseCalls = 0
    model.toggleWindow = { _ in toggleCalls += 1; return false }
    model.raiseWindow = { _ in raiseCalls += 1; return false }

    let ref = AppRef(
        bundleID: "com.example.missing",
        url: URL(fileURLWithPath: "/nonexistent/Missing.app"),
        name: "Missing")
    let window = WindowRef(pid: 999_999, title: "Stale Title", isMinimized: false)
    let item = DockItem(kind: .window(ref, window), isRunning: true, pid: 999_999)

    model.press(item)
    #expect(toggleCalls == 1)
    #expect(raiseCalls == 0)
}

/// In grouped mode, pressing a frontmost multi-window app cell must fall through to window cycling
/// rather than minimising its focused window via `toggleWindow`; a single-window app still toggles.
@MainActor
@Test func groupedFrontmostMultiWindowAppPressCyclesInsteadOfMinimising() {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("dockharbor-group-press-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    var settings = Settings()
    settings.separateWindows = false
    let persistence = Persistence(directory: dir)
    let running = RunningAppsService()
    defer { running.stop() }
    let model = DockModel(persistence: persistence, running: running, settings: settings)
    model.hasWindowInformation = { true }

    var toggled: [DockHarbor.WindowRef] = []
    var cycled: [(pid_t, Int)] = []
    model.toggleWindow = { ref in toggled.append(ref); return true }
    model.cycleWindows = { pid, offset in cycled.append((pid, offset)); return true }

    if let active = running.apps.first(where: { $0.isActive && $0.bundleIdentifier != nil && $0.bundleURL != nil }),
       let bundleID = active.bundleIdentifier,
       let url = active.bundleURL {
        let pid = active.processIdentifier
        let ref = AppRef(bundleID: bundleID, url: url, name: active.localizedName ?? "App")
        let win1 = WindowRef(pid: pid, title: "One", isMinimized: false, isFocused: true, stableID: 1)
        let win2 = WindowRef(pid: pid, title: "Two", isMinimized: false, isFocused: false, stableID: 2)

        model.setWindows([pid: [win1, win2]])
        let grouped = DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, pid: pid, instance: pid)
        model.press(grouped)
        #expect(toggled.isEmpty)
        #expect(cycled.count == 1)
        #expect(cycled[0].0 == pid)
        #expect(cycled[0].1 == 1)

        toggled.removeAll()
        cycled.removeAll()
        model.setWindows([pid: [win1]])
        model.press(grouped)
        #expect(toggled == [win1])
        #expect(cycled.isEmpty)
    } else {
        // Fallback when no regular app is frontmost: still verify multi-window skips toggleWindow
        // while single-window routes through toggleWindow.
        let pid: pid_t = 999_998
        let ref = AppRef(
            bundleID: "com.example.multi",
            url: URL(fileURLWithPath: "/nonexistent/Multi.app"),
            name: "Multi")
        let win1 = WindowRef(pid: pid, title: "One", isMinimized: false, isFocused: true, stableID: 1)
        let win2 = WindowRef(pid: pid, title: "Two", isMinimized: false, isFocused: false, stableID: 2)
        let grouped = DockItem(kind: .app(ref), isRunning: true, isFrontmost: true, pid: pid)

        model.setWindows([pid: [win1, win2]])
        model.press(grouped)
        #expect(toggled.isEmpty)

        model.setWindows([pid: [win1]])
        model.press(grouped)
        #expect(toggled == [win1])
    }
}
