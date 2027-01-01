import AppKit
import Testing
@testable import DockHarbor

@Test func sameTitleWindowIdentityAndOrdinalSurviveFocusOrderAndRename() {
    var table = WindowIdentityTable<String>()
    let a = WindowIdentityTable<String>.Candidate(element: "a", number: nil, title: "ChatGPT")
    let b = WindowIdentityTable<String>.Candidate(element: "b", number: nil, title: "ChatGPT")
    let first = table.update(pid: 10, candidates: [a, b], equal: ==)
    let reordered = table.update(pid: 10, candidates: [b, a], equal: ==)
    #expect(first.map(\.id) == reordered.map(\.id))
    #expect(reordered.map(\.ordinal) == [1, 2])
    #expect(reordered.map(\.needsNumber) == [true, true])
    var renamed = b
    renamed.title = "Another conversation"
    let changed = table.update(pid: 10, candidates: [renamed, a], equal: ==)
    #expect(changed.map(\.id) == first.map(\.id))
    #expect(changed.last?.candidate.title == "Another conversation")
}

@Test func closedWindowTokenCannotBindToAReplacementEvenWithReusedNumber() {
    var table = WindowIdentityTable<String>()
    let a = WindowIdentityTable<String>.Candidate(element: "a", number: 23, title: "ChatGPT")
    let b = WindowIdentityTable<String>.Candidate(element: "b", number: 24, title: "ChatGPT")
    let old = table.update(pid: 10, candidates: [a, b], equal: ==)
    table.remove(pid: 10, element: "a", equal: ==)
    let replacement = WindowIdentityTable<String>.Candidate(element: "new", number: 23, title: "ChatGPT")
    let new = table.update(pid: 10, candidates: [replacement, b], equal: ==)
    #expect(table.record(pid: 10, id: old[0].id) == nil)
    #expect(new[0].id == old[1].id)
    #expect(new[1].id != old[0].id)
    table.forget(pid: 10)
    #expect(table.record(pid: 10, id: new[0].id) == nil)
}

@Test func stableWindowNumberCanRebindOnlyWhenPreviousAXReferenceIsValidated() {
    var table = WindowIdentityTable<String>()
    let a = WindowIdentityTable<String>.Candidate(element: "a", number: 23, title: "ChatGPT")
    let first = table.update(pid: 10, candidates: [a], equal: ==)
    let fresh = WindowIdentityTable<String>.Candidate(element: "fresh", number: 23, title: "ChatGPT")
    let rebound = table.update(pid: 10, candidates: [fresh], equal: ==, canRebind: { _ in true })
    #expect(first.first?.id == rebound.first?.id)
    let recycled = WindowIdentityTable<String>.Candidate(element: "replacement", number: 23, title: "ChatGPT")
    let replaced = table.update(pid: 10, candidates: [recycled], equal: ==)
    #expect(replaced.first?.id != rebound.first?.id)
}

@Test func windowRefDisplayNameAndStableIDAreSeparate() {
    var window = WindowRef(pid: 10, title: "ChatGPT", isMinimized: false, stableID: 1, displayOrdinal: 2)
    let id = window.id
    #expect(window.displayTitle == "ChatGPT (2)")
    window.title = "Renamed"
    window.isFocused = true
    window.isMinimized = true
    #expect(window.id == id)
    #expect(window.displayTitle == "Renamed (2)")
}

private func windowTask(_ pid: pid_t, _ ordinal: Int, display: CGDirectDisplayID = 1) -> DockItem {
    let app = AppRef(bundleID: "test.chat", url: URL(fileURLWithPath: "/Applications/Chat.app"), name: "ChatGPT")
    let ref = WindowRef(pid: pid, title: "ChatGPT", isMinimized: ordinal == 2,
                        isFocused: ordinal == 1, stableID: UInt64(ordinal),
                        displayOrdinal: ordinal, display: display)
    return DockItem(kind: .window(app, ref), isRunning: true, isFrontmost: ordinal == 1,
                    windowCount: 1, pid: pid, displays: [display])
}

@Test func narrowBarCombinesOnlyWindowsForTheSameProcessAndWideBarRestoresOriginalOrder() {
    let items = [windowTask(10, 1), windowTask(10, 2), windowTask(20, 1)]
    func fit(_ width: CGFloat) -> [DockItem] {
        WindowTaskGrouping.fit(items, available: width, rows: 1, labelExtra: 30,
                               minimum: { _ in 36 }, desired: { _ in 140 })
    }
    let narrow = fit(145)
    #expect(narrow.count == 2)
    #expect(narrow[0].groupedWindows.map(\.id) == items.prefix(2).compactMap { $0.windowReference?.id })
    #expect(narrow[0].opensMenuOnClick)
    #expect(narrow[0].focusedWindow == 0)
    #expect(narrow[1].id == items[2].id)
    #expect(fit(650) == items)
}

@MainActor
@Test func barProjectionIsIndependentPerDisplayAndExpandsWhenSpaceReturns() {
    var settings = Settings()
    settings.itemStyle = .expanded
    settings.spanMode = .fullSpan
    settings.separateWindows = true
    let items = [windowTask(10, 1), windowTask(10, 2), windowTask(20, 1, display: 2)]
    let small = BarContentView()
    let wide = BarContentView()
    let firstDisplay = BarComposition.onDisplay(items, 1)
    small.configure(items: firstDisplay, settings: settings, thickness: 32, scale: 2, availableLength: 100)
    wide.configure(items: items, settings: settings, thickness: 32, scale: 2, availableLength: 1200)
    #expect(small.items.count == 1)
    #expect(small.items.first?.groupedWindows.count == 2)
    #expect(wide.items == items)
    small.configure(items: firstDisplay, settings: settings, thickness: 32, scale: 2, availableLength: 1200)
    #expect(small.items == firstDisplay)
    #expect(wide.items == items)
}

@Test func focusControlsMinimizeOnlyForTheExactFrontmostWindow() {
    func shouldMinimize(_ focused: Bool, minimized: Bool = false, fullScreen: Bool = false,
                        frontmost: Bool = true, offSpace: Bool = false, proxy: Bool = false) -> Bool {
        WindowInteractionPolicy.shouldMinimize(frontmost: frontmost, focused: focused,
            minimized: minimized, fullScreen: fullScreen, offSpace: offSpace, menuProxy: proxy)
    }
    #expect(shouldMinimize(true))
    #expect(!shouldMinimize(false))
    #expect(!shouldMinimize(true, minimized: true))
    #expect(!shouldMinimize(true, fullScreen: true))
    #expect(!shouldMinimize(true, frontmost: false))
    #expect(!shouldMinimize(true, offSpace: true))
    #expect(!shouldMinimize(true, proxy: true))
}

@Test func previewMatchesExactNumberOrUniqueFrameAndNeverAnAmbiguousTitle() {
    let frameA = CGRect(x: 10, y: 10, width: 900, height: 700)
    let frameB = CGRect(x: 30, y: 30, width: 900, height: 700)
    let candidates = [
        WindowPreviewMatcher.Candidate(pid: 10, number: 2, title: "ChatGPT", frame: frameB),
        WindowPreviewMatcher.Candidate(pid: 10, number: 1, title: "ChatGPT", frame: frameA),
        WindowPreviewMatcher.Candidate(pid: 11, number: 3, title: "ChatGPT", frame: frameA),
    ]
    var reference = WindowRef(pid: 10, title: "ChatGPT", isMinimized: false, stableID: 1, windowNumber: 1)
    #expect(WindowPreviewMatcher.match(reference, candidates: candidates) == 1)
    reference.windowNumber = nil
    #expect(WindowPreviewMatcher.match(reference, candidates: candidates) == nil)
    reference.frame = frameA
    #expect(WindowPreviewMatcher.match(reference, candidates: candidates) == 1)
    var ambiguous = candidates
    ambiguous[0].frame = frameA
    #expect(WindowPreviewMatcher.match(reference, candidates: ambiguous) == nil)
}

@Test func liveWindowTemporarilyMissingFromActiveSpaceKeepsItsIdentity() {
    var table = WindowIdentityTable<String>()
    let window = WindowIdentityTable<String>.Candidate(element: "otherSpace", number: 42, title: "ChatGPT")
    let first = table.update(pid: 10, candidates: [window], equal: ==)
    let dormant = table.update(pid: 10, candidates: [], equal: ==, retainMissing: { _ in true })
    #expect(dormant.isEmpty)
    let returned = table.update(pid: 10, candidates: [window], equal: ==)
    #expect(first.first?.id == returned.first?.id)
    _ = table.update(pid: 10, candidates: [], equal: ==)
    if let id = first.first?.id { #expect(table.record(pid: 10, id: id) == nil) }
}

@Test func TH10ExternalToggle() {
    let element = AXUIElementCreateApplication(42)
    func makeWindow(
        minimized: Bool = false,
        fullScreen: Bool = false,
        offSpace: Bool = false,
        menuProxy: Bool = false
    ) -> AppWindow {
        AppWindow(
            element: element,
            title: "Doc",
            subrole: kAXStandardWindowSubrole as String,
            isMinimized: minimized,
            isFullScreen: fullScreen,
            isMenuProxy: menuProxy,
            isOffSpace: offSpace)
    }

    func run(
        frontmostPID: pid_t?,
        window: AppWindow,
        focusMatches: Bool = true,
        minimizeResult: Bool = true,
        raiseResult: Bool = true
    ) -> (result: Bool, log: [String]) {
        var log: [String] = []
        let result = WindowService.toggleExternal(
            targetPID: 42,
            frontmostPID: frontmostPID,
            window: window,
            matchesFocus: { log.append("focus"); return focusMatches },
            minimize: { log.append("minimize"); return minimizeResult },
            raise: { log.append("raise"); return raiseResult })
        return (result, log)
    }

    // Background / nil frontmost -> skip focus, raise only.
    for pid in [nil, pid_t(41)] as [pid_t?] {
        let ok = run(frontmostPID: pid, window: makeWindow())
        #expect(ok.result == true, "frontmost=\(String(describing: pid))")
        #expect(ok.log == ["raise"], "frontmost=\(String(describing: pid))")

        let fail = run(frontmostPID: pid, window: makeWindow(), raiseResult: false)
        #expect(fail.result == false, "frontmost=\(String(describing: pid))")
        #expect(fail.log == ["raise"], "frontmost=\(String(describing: pid))")
    }

    // Frontmost + normal window -> query focus first.
    let focusedMin = run(frontmostPID: 42, window: makeWindow(), focusMatches: true, minimizeResult: true)
    #expect(focusedMin.result == true)
    #expect(focusedMin.log == ["focus", "minimize"])

    let focusedMinFail = run(frontmostPID: 42, window: makeWindow(), focusMatches: true, minimizeResult: false)
    #expect(focusedMinFail.result == false)
    #expect(focusedMinFail.log == ["focus", "minimize"])

    let unfocusedRaise = run(frontmostPID: 42, window: makeWindow(), focusMatches: false, raiseResult: true)
    #expect(unfocusedRaise.result == true)
    #expect(unfocusedRaise.log == ["focus", "raise"])

    let unfocusedRaiseFail = run(frontmostPID: 42, window: makeWindow(), focusMatches: false, raiseResult: false)
    #expect(unfocusedRaiseFail.result == false)
    #expect(unfocusedRaiseFail.log == ["focus", "raise"])

    // Each non-minimizable flag skips focus and only raises.
    let flaggedCases: [(String, AppWindow)] = [
        ("minimized", makeWindow(minimized: true)),
        ("fullScreen", makeWindow(fullScreen: true)),
        ("offSpace", makeWindow(offSpace: true)),
        ("menuProxy", makeWindow(menuProxy: true)),
    ]
    for (label, window) in flaggedCases {
        let ok = run(frontmostPID: 42, window: window, focusMatches: true, raiseResult: true)
        #expect(ok.result == true, "flag=\(label)")
        #expect(ok.log == ["raise"], "flag=\(label)")

        let fail = run(frontmostPID: 42, window: window, focusMatches: true, raiseResult: false)
        #expect(fail.result == false, "flag=\(label)")
        #expect(fail.log == ["raise"], "flag=\(label)")
    }
}
