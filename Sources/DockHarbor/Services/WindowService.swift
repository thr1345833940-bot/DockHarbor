import AppKit
import ApplicationServices

@MainActor
final class WindowService {
    var isTrusted: Bool { AXIsProcessTrusted() }

    final class SharedAXState: @unchecked Sendable {
        let lock = NSLock()
        var fullScreenCache: [pid_t: [AXUIElement]] = [:]
        var didTimeOut: [pid_t: Bool] = [:]
        var identities = WindowIdentityTable<AXUIElement>()
    }

    let sharedState = SharedAXState()
    private var ownIdentities = WindowIdentityTable<NSWindow>()
    private var activationRequests = RequestTokens()

    func invalidateActivationRequest() {
        activationRequests.invalidateAll()
    }

    // A private symbol is optional. The session table also works with public AX element equality.
    private typealias WindowNumberFunction = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> Int32
    nonisolated private static let windowNumberFunction: WindowNumberFunction? = {
        guard let handle = dlopen(nil, RTLD_LAZY),
              let symbol = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: WindowNumberFunction.self)
    }()

    nonisolated static func windowNumber(_ element: AXUIElement) -> CGWindowID? {
        var number: CGWindowID = 0
        guard let function = windowNumberFunction, function(element, &number) == 0, number != 0 else { return nil }
        return number
    }

    func forgetWindowProcess(_ pid: pid_t) {
        sharedState.lock.withLock {
            sharedState.identities.forget(pid: pid)
            sharedState.fullScreenCache.removeValue(forKey: pid)
            sharedState.didTimeOut.removeValue(forKey: pid)
        }
    }

    func forgetWindow(pid: pid_t, element: AXUIElement) {
        sharedState.lock.withLock {
            sharedState.identities.remove(pid: pid, element: element, equal: CFEqual)
        }
    }

    /// Raises the system prompt. There is no way to grant this programmatically, and no way to
    /// re-prompt once the user has answered — after that they must use System Settings.
    func requestTrust() {
        // The SDK exposes the key as a mutable global, which Swift 6 will not let us touch; its
        // value is a documented constant string.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    private var fullScreenCache: [pid_t: [AXUIElement]] {
        get {
            sharedState.lock.lock()
            defer { sharedState.lock.unlock() }
            return sharedState.fullScreenCache
        }
        set {
            sharedState.lock.lock()
            sharedState.fullScreenCache = newValue
            sharedState.lock.unlock()
        }
    }

    /// Whether each app's last Accessibility read timed out. `nil` for an app never read.
    private var didTimeOut: [pid_t: Bool] {
        get {
            sharedState.lock.lock()
            defer { sharedState.lock.unlock() }
            return sharedState.didTimeOut
        }
        set {
            sharedState.lock.lock()
            sharedState.didTimeOut = newValue
            sharedState.lock.unlock()
        }
    }

    /// Whether the app failed to answer its last Accessibility read.
    ///
    /// Only ever true with Accessibility granted — without it every read fails as `apiDisabled`
    /// long before any timeout, which is a fact about us rather than about the app.
    func didFailToAnswer(pid: pid_t) -> Bool { didTimeOut[pid] ?? false }

    /// AX calls are synchronous IPC into another process. A hung app would otherwise block the bar
    /// for the default six seconds; a quarter of a second is far longer than a healthy app needs.
    nonisolated static let messagingTimeout: Float = 0.12
    /// Off-main-thread timeout for full-screen detection; Electron and browsers can exceed 120ms
    /// while animating a Space transition.
    nonisolated static let fullScreenQueryTimeout: Float = 0.4
    /// Long enough for the activation to land before the menu item is pressed.
    private static let menuPressDelay: TimeInterval = 0.2

    /// Every AX window the app exposes, including the ones that are not worth a button.
    ///
    /// Unfiltered on purpose: `isDialog` has to be evaluated over the whole set, and an alert panel
    /// is exactly the kind of entry a listable-only sweep would throw away.
    /// - Parameter includingOffSpace: also ask for the focused and main windows and fold in
    ///   anything `AXWindows` left out. Two extra round trips per app, so it is off by default and
    ///   asked for only where the window server says there is something to find — §5.16's whole
    ///   point is that a per-app AX call on every sweep is what made the bar lag.
    /// - Parameter includingDisplays: also read each window's position, so it can be told which
    ///   display it is on. One more round trip *per window*, against four the sweep already makes,
    ///   so it is asked for only by the one mode that filters bars by display.
    func windows(
        for pid: pid_t, includingOffSpace: Bool = false, includingDisplays: Bool = false
    ) -> [AppWindow] {
        guard isTrusted else { return [] }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, WindowService.messagingTimeout)

        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
        // An AX read is a synchronous message to the app's own event loop, so an app that does not
        // answer inside the timeout is an app that is not pumping it — which is exactly what "not
        // responding" means. Recorded here rather than probed separately: the sweep is already
        // asking, and a second round trip per app is the cost this service exists to avoid.
        didTimeOut[pid] = status == .cannotComplete
        guard status == .success, let elements = value as? [AXUIElement] else { return [] }

        // `AXWindows` only ever lists the active Space's windows, but `AXFocusedWindow` and
        // `AXMainWindow` happily hand back an element for one on another Space — measured: VS Code
        // enumerated one window while its focused window was a different, full-screen one. Folding
        // them in recovers that window with its real title and a raisable element, which a count
        // from the window server could never give us.
        var offSpace: [AXUIElement] = []
        for attribute in includingOffSpace ? [kAXFocusedWindowAttribute, kAXMainWindowAttribute] : [] {
            var found: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                application, attribute as CFString, &found) == .success,
                let found
            else { continue }
            let window = found as! AXUIElement
            // Anything `AXWindows` already returned is on this Space; only what it left out is not.
            guard !elements.contains(where: { CFEqual($0, window) }),
                  !offSpace.contains(where: { CFEqual($0, window) })
            else { continue }
            offSpace.append(window)
        }

        var windows = elements.map { describe($0, isOffSpace: false, wantsDisplay: includingDisplays) }
        guard includingOffSpace else {
            remember(windows, for: pid)
            return windows
        }

        windows += offSpace.map { describe($0, isOffSpace: true, wantsDisplay: includingDisplays) }
        // Remembered *after* the fold-in and *before* the recovery: an element reached through the
        // focused-window attribute is often the only time we ever see that window, so dropping it
        // here is what leaves the cache empty and the button unable to target anything. Recovered
        // windows come out of the cache and have no business going back into it.
        remember(windows, for: pid)
        windows += recoveredFullScreenWindows(
            for: pid, excluding: windows, wantsDisplay: includingDisplays)
        windows += menuListedWindows(pid: pid, application: application, known: windows)
        return windows
    }

    /// Windows the app lists in its Window menu that Accessibility will not enumerate.
    ///
    /// The menu is found without knowing its name — localisation would make that unreliable — by
    /// looking for the run of items at the end of a menu that contains a window we already know
    /// about. That match is also the proof it is the window list rather than some other trailing
    /// group, so an app laid out differently yields nothing rather than nonsense.
    private func menuListedWindows(
        pid: pid_t, application: AXUIElement, known: [AppWindow]
    ) -> [AppWindow] {
        let knownTitles = Set(known.map(\.title).filter { !$0.isEmpty })
        guard !knownTitles.isEmpty, let bar = element(application, kAXMenuBarAttribute) else { return [] }

        // The Window menu sits near the end, so searching backwards usually stops on the second try.
        for menu in (children(bar) ?? []).reversed() {
            guard let contents = children(menu)?.first, let items = children(contents) else { continue }
            let titled = items.map { ($0, string(of: $0, kAXTitleAttribute) ?? "") }
            // Separators come through as untitled items; the window list is the run after the last.
            guard let separator = titled.lastIndex(where: { $0.1.isEmpty }) else { continue }
            let group = titled[(separator + 1)...]
            guard group.contains(where: { knownTitles.contains($0.1) }) else { continue }

            return group
                .filter { !$0.1.isEmpty && !knownTitles.contains($0.1) }
                .map { item, title in
                    AppWindow(
                        element: item,
                        title: title,
                        subrole: kAXStandardWindowSubrole as String,
                        isMinimized: false,
                        isFullScreen: false,
                        isMenuProxy: true,
                        isOffSpace: true)
                }
        }
        return []
    }

    private func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(parent, WindowService.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success,
              let value
        else { return nil }
        let child = value as! AXUIElement
        AXUIElementSetMessagingTimeout(child, WindowService.messagingTimeout)
        return child
    }

    private func children(_ parent: AXUIElement) -> [AXUIElement]? {
        AXUIElementSetMessagingTimeout(parent, WindowService.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            parent, kAXChildrenAttribute as CFString, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }

    private func describe(
        _ element: AXUIElement, isOffSpace: Bool, wantsDisplay: Bool = false
    ) -> AppWindow {
        AppWindow(
            element: element,
            title: string(of: element, kAXTitleAttribute) ?? "",
            subrole: string(of: element, kAXSubroleAttribute) ?? "",
            isMinimized: bool(of: element, kAXMinimizedAttribute) ?? false,
            isFullScreen: bool(of: element, "AXFullScreen") ?? false,
            isOffSpace: isOffSpace,
            display: wantsDisplay ? display(of: element) : nil)
    }

    /// The display a window belongs to, judged by its origin.
    ///
    /// The origin rather than the centre because the centre costs a second read for its size, and a
    /// window straddling two displays has no right answer anyway — only a consistent one. This is
    /// the same rule `fullScreenDisplays` has always used.
    private func display(of element: AXUIElement) -> CGDirectDisplayID? {
        guard let origin = point(of: element, kAXPositionAttribute) else { return nil }
        return displayContaining(origin)
    }

    private func remember(_ windows: [AppWindow], for pid: pid_t) {
        let seen = windows.filter(\.isFullScreen).map(\.element)
        guard !seen.isEmpty else { return }
        var known = fullScreenCache[pid] ?? []
        for element in seen where !known.contains(where: { CFEqual($0, element) }) {
            known.append(element)
        }
        fullScreenCache[pid] = known
    }

    /// Full-screen windows we hold an element for that the current AX list no longer contains —
    /// which is exactly a window that has moved out of the Space we are on.
    ///
    /// Each is validated by reading its title: a closed window's element answers nothing, which is
    /// also how the cache is pruned.
    private func recoveredFullScreenWindows(
        for pid: pid_t, excluding current: [AppWindow], wantsDisplay: Bool = false
    ) -> [AppWindow] {
        guard let cached = fullScreenCache[pid], !cached.isEmpty else { return [] }
        var alive: [AXUIElement] = []
        var recovered: [AppWindow] = []

        for element in cached {
            guard let title = string(of: element, kAXTitleAttribute) else { continue }
            alive.append(element)
            guard !current.contains(where: { CFEqual($0.element, element) }) else { continue }
            recovered.append(AppWindow(
                element: element,
                title: title,
                subrole: string(of: element, kAXSubroleAttribute) ?? (kAXStandardWindowSubrole as String),
                isMinimized: false,
                isFullScreen: true,
                isOffSpace: true,
                // The Space is elsewhere but the element is live, so it still knows its display —
                // and a full-screen Space belongs to exactly one.
                display: wantsDisplay ? display(of: element) : nil))
        }

        fullScreenCache[pid] = alive.isEmpty ? nil : alive
        return recovered
    }

    /// The windows the user can actually pick out of a list.
    func listableWindows(for pid: pid_t) -> [AppWindow] {
        // A menu or a click is a one-off, so it can always afford to look everywhere.
        windows(for: pid, includingOffSpace: true).filter(\.isListable)
    }

    /// Displays whose *current* Space is a full-screen one, judged from these windows.
    ///
    /// Deliberately not every full-screen window: an app can hold one on a Space nobody is looking
    /// at, and counting that would tell the bar it is in full screen while the user is on an
    /// ordinary desktop — which, with "Reveal on Hover", makes an un-auto-hidden bar auto-hide.
    ///
    /// Only the full-screen windows are asked for their position, so this costs nothing on the
    /// overwhelmingly common path where an app has none.
    func fullScreenDisplays(among windows: [AppWindow]) -> Set<CGDirectDisplayID> {
        var displays: Set<CGDirectDisplayID> = []
        for window in windows where window.showsActiveSpaceFullScreen {
            guard let origin = point(of: window.element, kAXPositionAttribute),
                  let display = displayContaining(origin) else { continue }
            displays.insert(display)
        }
        return displays
    }

    /// Whether the frontmost app's focused window is natively full-screen, and which display it is
    /// on. Authoritative, unlike the geometric guess in `FullScreenMonitor` — but only available
    /// once the user has granted Accessibility.
    func focusedWindowFullScreen(pid: pid_t) -> (display: CGDirectDisplayID, isFullScreen: Bool)? {
        guard isTrusted else { return nil }
        let bounds: [(CGDirectDisplayID, CGRect)] = NSScreen.screens.compactMap { screen in
            guard let id = ScreenMetrics.displayID(of: screen) else { return nil }
            return (id, CGDisplayBounds(id))
        }
        let result = Self.queryFullScreenDisplays(pid: pid, displayBounds: bounds)
        if let display = result.displays.sorted().first { return (display, true) }
        guard result.complete, let display = bounds.first?.0 else { return nil }
        return (display, false)
    }

    private func point(of element: AXUIElement, _ attribute: String) -> CGPoint? {
        AXUIElementSetMessagingTimeout(element, WindowService.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let axValue = value, CFGetTypeID(axValue) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(axValue as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    /// AX reports positions in Core Graphics coordinates (top-left origin), which is also what
    /// `CGDisplayBounds` uses — so no flipping is needed here.
    private func displayContaining(_ point: CGPoint) -> CGDirectDisplayID? {
        NSScreen.screens
            .compactMap { ScreenMetrics.displayID(of: $0) }
            .first { CGDisplayBounds($0).contains(point) }
    }

    /// Raises the window after the focused one, wrapping around — or, with a negative `offset`,
    /// the one before it.
    ///
    /// What clicking an already-frontmost app with several windows should do: step through them,
    /// the way ⌘` does, rather than hiding an app the user is plainly still working in. Scrolling on
    /// the cell steps both ways.
    func cycleWindow(pid: pid_t, by offset: Int = 1) -> Bool {
        invalidateActivationRequest()
        if pid == WindowService.ownPID { return cycleOwn(by: offset) }
        let records = sharedState.lock.withLock { sharedState.identities.snapshot(pid: pid) }
            .sorted { $0.ordinal < $1.ordinal }
        guard records.count > 1 else { return false }
        let application = AXUIElementCreateApplication(pid)
        let focused = element(application, kAXFocusedWindowAttribute)
        let focusedNumber = focused.flatMap(Self.windowNumber)
        let current = records.firstIndex { record in
            focused.map { CFEqual($0, record.candidate.element) } == true
                || (focusedNumber != nil && record.candidate.number == focusedNumber)
        }
        let index = current.map { Self.stepped(from: $0, by: offset, count: records.count) } ?? 0
        let record = records[index]
        let reference = WindowRef(pid: pid, title: record.candidate.title, isMinimized: false,
            isOffSpace: true, stableID: record.id, windowNumber: record.candidate.number)
        return raiseWindow(reference)
    }

    /// The order to step through an app's windows in: the title order the bar already lays its
    /// window buttons out in, and pointedly *not* the z-order `AXWindows` hands back.
    ///
    /// Cycling by z-order is what stopped an app at two windows however many it had. Raising a
    /// window makes it the front one, so the list the next click sees has the window just raised
    /// at the head and the one before it immediately after — "the window after the focused one"
    /// is forever the window the last click came from, and the other three never come up.
    ///
    /// Position breaks ties between windows sharing a title, since unlike the array order it
    /// stays put when focus moves; the index behind it settles the rest, so the sequence is fully
    /// determined and does not lean on `sorted` being stable, which it is not.
    ///
    /// - Returns: indices into `keys`, in cycle order.
    nonisolated static func cycleOrder(_ keys: [CycleKey]) -> [Int] {
        keys.indices.sorted { left, right in
            let (a, b) = (keys[left], keys[right])
            switch a.title.localizedStandardCompare(b.title) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: break
            }
            if a.origin.x != b.origin.x { return a.origin.x < b.origin.x }
            if a.origin.y != b.origin.y { return a.origin.y < b.origin.y }
            return left < right
        }
    }

    /// Value-type snapshot of an app's windows, ordered by title so buttons keep their positions.
    ///
    /// AX returns windows in z-order, which changes every time the user switches between them —
    /// laying buttons out in that order would make them shuffle as you work.
    func windowRefs(for pid: pid_t) -> [WindowRef] {
        windowRefs(for: pid, from: windows(for: pid), includeFocus: true)
    }

    /// Whether the app has a minimised window the bar would list, read live rather than from the
    /// last sweep: the sweep may not have caught the minimise yet, and for our own process nothing
    /// prompts one. Our own windows need no permission; anyone else's need Accessibility, and
    /// without it the answer is no.
    ///
    /// **Measured on macOS 27.0**, with an AppKit window: it leaves the screen 3–7ms before
    /// `isMiniaturized` turns true, and the app's main thread is busy with the animation until
    /// about then. So a scan that finds it gone cannot land in that gap for our own windows. For
    /// anyone else's, the AX read is answered by that same busy main thread, so it should wait out
    /// the gap well inside `messagingTimeout` — inferred from the stall, not measured through AX.
    func hasMinimisedWindow(pid: pid_t) -> Bool {
        if pid == WindowService.ownPID { return ownWindowRefs().contains(where: \.isMinimized) }
        return windows(for: pid).contains { $0.isMinimized && $0.isListable }
    }

    /// - Parameter includeFocus: only the frontmost app needs its focused window identified — for
    ///   any other app no window draws as active, and the lookup is a wasted round trip into a
    ///   process that may be slow to answer.
    func windowRefs(for pid: pid_t, from windows: [AppWindow], includeFocus: Bool) -> [WindowRef] {
        let application = AXUIElementCreateApplication(pid)
        let focused = includeFocus ? element(application, kAXFocusedWindowAttribute) : nil
        let fallback = NSRunningApplication(processIdentifier: pid)?.localizedName
            ?? String(localized: "Window", comment: "Stand-in name for a window that has no title and no app name")
        return makeRefs(pid: pid, windows: windows, fallbackTitle: fallback, focused: focused)
    }

    /// Re-resolves the session window identity at the moment of the click.
    @discardableResult
    func raiseWindow(_ reference: WindowRef) -> Bool {
        invalidateActivationRequest()
        if reference.pid == WindowService.ownPID { return raiseOwn(reference) }
        guard let window = resolve(reference) else { return false }
        return raise(window, pid: reference.pid)
    }

    /// Read the live focus before acting; the cached focus can lag behind rapid clicks.
    nonisolated static func toggleExternal(
        targetPID: pid_t, frontmostPID: pid_t?, window: AppWindow,
        matchesFocus: () -> Bool, minimize: () -> Bool, raise: () -> Bool
    ) -> Bool {
        let frontmost = frontmostPID == targetPID
        if frontmost && !window.isMinimized && !window.isFullScreen
            && !window.isOffSpace && !window.isMenuProxy,
           WindowInteractionPolicy.shouldMinimize(
               frontmost: frontmost, focused: matchesFocus(),
               minimized: window.isMinimized, fullScreen: window.isFullScreen,
               offSpace: window.isOffSpace, menuProxy: window.isMenuProxy) {
            return minimize()
        }
        return raise()
    }

    @discardableResult
    func toggleWindow(_ reference: WindowRef) -> Bool {
        invalidateActivationRequest()
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let frontmost = frontmostPID == reference.pid
        if reference.pid == WindowService.ownPID {
            guard let window = resolveOwn(reference) else { return false }
            if WindowInteractionPolicy.shouldMinimize(frontmost: frontmost, focused: window.isKeyWindow,
                minimized: window.isMiniaturized, fullScreen: window.styleMask.contains(.fullScreen),
                offSpace: false, menuProxy: false) {
                window.miniaturize(nil)
            } else {
                if window.isMiniaturized { window.deminiaturize(nil) }
                activateOwn(window)
            }
            return true
        }
        guard let window = resolve(reference) else { return false }
        return Self.toggleExternal(
            targetPID: reference.pid, frontmostPID: frontmostPID, window: window,
            matchesFocus: {
                let app = AXUIElementCreateApplication(reference.pid)
                AXUIElementSetMessagingTimeout(app, WindowService.messagingTimeout)
                let focused = element(app, kAXFocusedWindowAttribute)
                return focused.map { candidate in
                    if CFEqual(candidate, window.element) { return true }
                    guard let number = Self.windowNumber(candidate) else { return false }
                    return number == Self.windowNumber(window.element)
                } ?? false
            },
            minimize: {
                AXUIElementSetAttributeValue(
                    window.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
            },
            raise: { raise(window, pid: reference.pid) })
    }

    @discardableResult
    func setMinimized(_ reference: WindowRef, _ minimized: Bool) -> Bool {
        invalidateActivationRequest()
        if reference.pid == WindowService.ownPID {
            guard let window = resolveOwn(reference) else { return false }
            minimized ? window.miniaturize(nil) : window.deminiaturize(nil)
            if !minimized { activateOwn(window) }
            return true
        }
        guard let window = resolve(reference), !window.isMenuProxy else { return false }
        guard AXUIElementSetAttributeValue(
            window.element, kAXMinimizedAttribute as CFString,
            minimized ? kCFBooleanTrue : kCFBooleanFalse) == .success else { return false }
        if !minimized {
            return raise(describe(window.element, isOffSpace: window.isOffSpace), pid: reference.pid)
        }
        return true
    }

    /// Closes one window, leaving the rest of its app alone.
    ///
    /// Accessibility exposes no close *action*, so this presses the window's own close button —
    /// which is also why it goes through the app's normal path: a document with unsaved changes
    /// still gets to put its sheet up, exactly as if the user had clicked the red dot.
    @discardableResult
    func closeWindow(_ reference: WindowRef) -> Bool {
        invalidateActivationRequest()
        if reference.pid == WindowService.ownPID {
            guard let window = resolveOwn(reference) else { return false }
            // `performClose` rather than `close`: it goes through the close button and the window's
            // delegate, which is the same path the AX branch below takes for everyone else.
            window.performClose(nil)
            return true
        }
        guard let window = resolve(reference), !window.isMenuProxy else { return false }
        guard let button = element(window.element, kAXCloseButtonAttribute) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    /// The live window a reference names, at the moment it is asked for.
    ///
    /// A reference is a value type built when the bar was last laid out; by the time the user acts
    /// on it the element behind it may be gone, so every mutation re-finds its target rather than
    /// holding one.
    // MARK: - Our own windows

    /// Our own process, which Accessibility declines to describe.
    nonisolated static let ownPID = ProcessInfo.processInfo.processIdentifier

    /// Our own windows, read from AppKit because Accessibility will not report them.
    ///
    /// **Measured on macOS 26.6:** `AXUIElementCopyAttributeValue` aimed at our own process returns
    /// `kAXErrorNotImplemented` (-25208) — immediately, not as a timeout — and
    /// `AXObserverAddNotification` on our own pid is refused the same way. macOS does not let a
    /// process inspect itself through Accessibility. Without this the one app whose settings window
    /// prompted the whole feature would be the one app the feature could not describe: it would get
    /// a cell reporting no windows, and a click that had nothing to raise.
    ///
    /// Nothing is lost by not using AX here — we hold these windows already. Only `.normal`-level
    /// windows are listed, which is the same cut `AccessoryAppsService` makes from outside at layer
    /// 0: the bar, the launcher, the tooltip and the edge trigger all sit above it, so this yields
    /// the settings and onboarding windows and nothing else.
    func ownWindowRefs() -> [WindowRef] {
        let records = ownIdentities.update(pid: Self.ownPID, candidates: sortedOwnWindows().map { window in
            .init(element: window, number: nil,
                  title: ownTitle(of: window))
        }, equal: { $0 === $1 })
        return records.map { record in
            let window = record.candidate.element
            return WindowRef(pid: Self.ownPID, title: record.candidate.title,
                isMinimized: window.isMiniaturized, isFullScreen: window.styleMask.contains(.fullScreen),
                isFocused: window.isKeyWindow, stableID: record.id,
                windowNumber: window.windowNumber > 0 ? CGWindowID(window.windowNumber) : nil,
                displayOrdinal: record.needsNumber ? record.ordinal : nil,
                display: window.screen.flatMap(ScreenMetrics.displayID(of:)))
        }
    }

    /// A window with no title of its own falls back to the app's name, exactly as the AX path does.
    private func ownTitle(of window: NSWindow) -> String {
        window.title.isEmpty ? (NSRunningApplication.current.localizedName
            ?? String(localized: "Window", comment: "Stand-in name for a window that has no title and no app name")) : window.title
    }

    /// Sorted by title for the same reason the AX list is: z-order changes as the user works, and
    /// laying buttons out in it would make them shuffle.
    private func sortedOwnWindows() -> [NSWindow] {
        NSApplication.shared.windows
            .filter { $0.level == .normal && ($0.isVisible || $0.isMiniaturized) }
            .sorted { $0.windowNumber < $1.windowNumber }
    }

    /// The window a reference names, matched the way `resolve` matches an AX one.
    private func resolveOwn(_ reference: WindowRef) -> NSWindow? {
        guard let id = reference.stableID,
              let record = ownIdentities.record(pid: Self.ownPID, id: id) else { return nil }
        return sortedOwnWindows().first { $0 === record.candidate.element }
    }

    /// Brings our own front window back, whichever it is.
    ///
    /// This is what a click on our own cell ends up meaning. `ActivationPolicy` answers `.reopen`
    /// for any app that is running but not frontmost, and reopening an agent that is already running
    /// does nothing on its own — so without this the one cell the feature was asked for would be the
    /// one cell that did nothing when clicked. Never creates a window: the cell exists because a
    /// window does.
    @discardableResult
    func raiseOwnFrontWindow() -> Bool {
        let windows = sortedOwnWindows()
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        activateOwn(window)
        return true
    }

    private func raiseOwn(_ reference: WindowRef) -> Bool {
        guard let window = resolveOwn(reference) else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        activateOwn(window)
        return true
    }

    /// An agent has to ask for activation explicitly; ordering the window front on its own would
    /// leave it behind whatever the user was last in.
    private func activateOwn(_ window: NSWindow) {
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// `index` moved `offset` places through `count`, wrapping both ways.
    nonisolated static func stepped(from index: Int, by offset: Int, count: Int) -> Int {
        ((index + offset) % count + count) % count
    }

    private func cycleOwn(by offset: Int) -> Bool {
        let windows = sortedOwnWindows().filter { !$0.isMiniaturized }
        guard windows.count > 1 else { return false }
        let ordered = WindowService.cycleOrder(
            windows.map { CycleKey(title: ownTitle(of: $0), origin: $0.frame.origin) }
        ).map { windows[$0] }

        var index = 0
        if let found = ordered.firstIndex(where: \.isKeyWindow) {
            index = WindowService.stepped(from: found, by: offset, count: ordered.count)
        }
        activateOwn(ordered[index])
        return true
    }

    private func resolve(_ reference: WindowRef) -> AppWindow? {
        guard isTrusted, reference.isReachable, let id = reference.stableID,
              let app = NSRunningApplication(processIdentifier: reference.pid), !app.isTerminated,
              let record = sharedState.lock.withLock({
                  sharedState.identities.record(pid: reference.pid, id: id)
              }) else { return nil }

        let application = AXUIElementCreateApplication(reference.pid)
        AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
        guard status == .success, let elements = value as? [AXUIElement] else { return nil }

        func matches(_ element: AXUIElement, proxy: Bool, title: String) -> Bool {
            let candidate = WindowIdentityTable<AXUIElement>.Candidate(
                element: element, number: proxy ? nil : Self.windowNumber(element),
                title: title, isMenuProxy: proxy)
            guard WindowIdentityTable<AXUIElement>.matches(record.candidate, candidate, equal: CFEqual)
            else { return false }
            if !CFEqual(record.candidate.element, element) {
                return Self.axString(of: record.candidate.element, kAXRoleAttribute) == (kAXWindowRole as String)
                    && Self.windowNumber(record.candidate.element) == record.candidate.number
            }
            return true
        }
        if !record.candidate.isMenuProxy {
            let current = elements.filter { matches($0, proxy: false, title: reference.title) }
            if current.count == 1, let element = current.first {
                guard sharedState.lock.withLock({ sharedState.identities.record(pid: reference.pid, id: id) != nil })
                else { return nil }
                return describe(element, isOffSpace: false)
            }
            if current.count > 1 { return nil }
        }
        // Cross-Space recovery is only attempted for a reference already known to be elsewhere.
        guard reference.isOffSpace else { return nil }
        let available = listableWindows(for: reference.pid)
        if record.candidate.isMenuProxy,
           available.filter({ $0.title == record.candidate.title }).count != 1 { return nil }
        let candidates = available.filter {
            matches($0.element, proxy: $0.isMenuProxy, title: $0.title)
        }
        guard candidates.count == 1, let candidate = candidates.first,
              sharedState.lock.withLock({ sharedState.identities.record(pid: reference.pid, id: id) != nil })
        else { return nil }
        return candidate
    }

    /// Reliably activates `app` from a background agent (`LSUIElement`), working around macOS 14+
    /// cooperative activation rules that can silently ignore bare `NSRunningApplication.activate()`.
    private func bringAppToFront(_ app: NSRunningApplication, token: UUID, raising element: AXUIElement? = nil) {
        if app.isHidden { app.unhide() }
        let wasActive = app.isActive
        NSApplication.shared.yieldActivation(to: app)
        let activated = app.activate()
        guard !wasActive else { return }

        if let bundleURL = app.bundleURL {
            let sameBundleCount = app.bundleIdentifier.map {
                NSRunningApplication.runningApplications(withBundleIdentifier: $0).count
            } ?? 1
            if sameBundleCount <= 1 {
                let url = ApplicationURL.normalised(bundleURL)
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                let boxed = element.map { UncheckedAXElements(elements: [$0]) }
                let pid = app.processIdentifier
                let number = element.flatMap(Self.windowNumber)
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] running, error in
                    guard let boxed, error == nil, running?.processIdentifier == pid else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.activationRequests.finish("window", token: token),
                              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                              let target = boxed.elements.first,
                              Self.axString(of: target, kAXRoleAttribute) == kAXWindowRole as String,
                              (number == nil || number == Self.windowNumber(target)),
                              Self.axBool(of: target, kAXMinimizedAttribute) == false else { return }
                        AXUIElementSetMessagingTimeout(target, WindowService.messagingTimeout)
                        _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
                    }
                }
                return
            }
        }
        if !activated {
            _ = app.activate(options: [.activateAllWindows])
        }
    }

    /// Attempts AXRaise, then AXMain for custom-chrome windows. Always submits the application
    /// activation, even if both AX operations fail. Only a successful AXRaise is repeated after
    /// bringing the app forward. A true result means the request was handled, not that focus has
    /// already moved; callers must not issue a second open request in this case.
    nonisolated static func performWindowActivation(
        performRaise: () -> AXError,
        setMain: () -> AXError,
        bringForward: (Bool) -> Void
    ) -> Bool {
        let shouldReRaise = performRaise() == .success
        if !shouldReRaise { _ = setMain() }
        bringForward(shouldReRaise)
        return true
    }

    nonisolated static func pressUniqueProxy(
        _ candidates: [AppWindow], original: AXUIElement, press: (AXUIElement) -> Void
    ) {
        guard candidates.count == 1, let candidate = candidates.first,
              candidate.isMenuProxy, CFEqual(candidate.element, original) else { return }
        press(original)
    }

    /// True means the window activation request was handled, potentially through app activation
    /// or a delayed Window menu press. False means the target process is no longer available.
    @discardableResult
    func raise(_ window: AppWindow, pid: pid_t) -> Bool {
        let token = activationRequests.begin("window")
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return false
        }
        if app.isHidden { app.unhide() }

        if window.isMenuProxy {
            // Measured: the app has to be frontmost before its menu item will carry us across the
            // Space, so the activation leads and the press follows a beat later.
            bringAppToFront(app, token: token)
            let item = window.element
            let title = window.title
            DispatchQueue.main.asyncAfter(deadline: .now() + WindowService.menuPressDelay) { [weak self] in
                guard let self, self.activationRequests.finish("window", token: token),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      self.string(of: item, kAXTitleAttribute) == title else { return }
                let current = self.listableWindows(for: pid).filter { $0.title == title }
                Self.pressUniqueProxy(current, original: item) { element in
                    AXUIElementPerformAction(element, kAXPressAction as CFString)
                }
            }
            return true
        }
        AXUIElementSetMessagingTimeout(window.element, WindowService.messagingTimeout)
        if window.isMinimized {
            _ = AXUIElementSetAttributeValue(
                window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        // Raising makes it the app's front window; activating is then what follows it into its
        // Space. Some non-standard windows (e.g. Ghostty, Qt/Electron custom chrome) return
        // `actionUnsupported` for `kAXRaiseAction`, so fall back to `kAXMainAttribute` for
        // same-process window switching and never block bringing the app forward.
        return Self.performWindowActivation(
            performRaise: { AXUIElementPerformAction(window.element, kAXRaiseAction as CFString) },
            setMain: {
                AXUIElementSetAttributeValue(
                    window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
            },
            bringForward: { shouldReRaise in
                bringAppToFront(app, token: token, raising: shouldReRaise ? window.element : nil)
            })
    }

    private func string(of element: AXUIElement, _ attribute: String) -> String? {
        // The timeout on the application AX element does not carry over to its child windows.
        // Bound these reads too, especially while Finder is busy with a filesystem operation.
        AXUIElementSetMessagingTimeout(element, WindowService.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func bool(of element: AXUIElement, _ attribute: String) -> Bool? {
        AXUIElementSetMessagingTimeout(element, WindowService.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value
        else { return nil }
        // Comes back as a CFBoolean; NSNumber is handled too in case an app answers with one.
        if CFGetTypeID(value) == CFBooleanGetTypeID() { return CFBooleanGetValue((value as! CFBoolean)) }
        return (value as? NSNumber)?.boolValue
    }
}
