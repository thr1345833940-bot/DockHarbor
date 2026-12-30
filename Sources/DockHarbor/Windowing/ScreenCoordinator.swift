import HarborToolboxKit
import AppKit

/// Creates and tears down one bar per target screen, and keeps them correct across display changes.
@MainActor
final class ScreenCoordinator {
    private var controllers: [CGDirectDisplayID: BarWindowController] = [:]
    private weak var delegate: BarContentViewDelegate?
    private nonisolated(unsafe) var observer: NSObjectProtocol?

    var settings: Settings
    var items: [DockItem] = []
    var fullScreenDisplays: Set<CGDirectDisplayID> = []
    /// Fired whenever the set of persistently visible bar obstacles changes (screen topology,
    /// per-display visibility/edge/thickness, autohide, or full-screen state).
    var onObstaclesChange: (() -> Void)?
    /// What the bars are currently annotating their cells with, if anything.
    private(set) var overlay: BarOverlay?
    private(set) var activity: [pid_t: ActivitySample] = [:]
    private var toolboxIndicator: ToolboxIndicator = .idle
    private(set) var progress: [String: ProgressReport] = [:]
    private var coveringParkedDock = false
    private var lastObstacles: [CGDirectDisplayID: DisplayBarObstacle] = [:]

    init(settings: Settings, delegate: BarContentViewDelegate) {
        self.settings = settings
        self.delegate = delegate
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Screens that should currently host a bar, together with their stable display keys.
    private var targetScreens: [(screen: NSScreen, id: CGDirectDisplayID, key: String)] {
        let screens = NSScreen.screens
        let menuBarID = ScreenMetrics.menuBarScreen.flatMap(ScreenMetrics.displayID(of:))
        return screens.compactMap { screen in
            guard let id = ScreenMetrics.displayID(of: screen) else { return nil }
            let key = ScreenMetrics.displayKey(of: screen, among: screens)
            guard settings.showsBar(on: key, isMenuBarScreen: id == menuBarID) else { return nil }
            return (screen, id, key)
        }
    }

    /// What one display's bar shows. Every display either mirrors the strip or filters tasks to
    /// windows on that display, depending on global `screenMode` and any per-display override.
    private func items(for display: CGDirectDisplayID, key: String) -> [DockItem] {
        guard settings.filtersWindows(on: key) else { return items }
        return BarComposition.onDisplay(items, display)
    }

    /// Persistently visible (non-auto-hidden, non-full-screen-suppressed) bars by display ID.
    var barObstacles: [CGDirectDisplayID: DisplayBarObstacle] {
        var result: [CGDirectDisplayID: DisplayBarObstacle] = [:]
        for (id, controller) in controllers {
            if let obstacle = controller.barObstacle { result[id] = obstacle }
        }
        return result
    }

    /// Effective edge for the bar hosting `window`, falling back to global `settings.edge`.
    func edge(for window: NSWindow?) -> BarEdge {
        guard let window,
              let controller = controllers.values.first(where: { $0.panel === window }) else {
            return settings.edge
        }
        return controller.settings.edge
    }

    /// Effective settings for the bar on the menu-bar display, if one is currently shown.
    var menuBarDisplaySettings: Settings? {
        guard let screen = ScreenMetrics.menuBarScreen,
              let id = ScreenMetrics.displayID(of: screen) else { return nil }
        return controllers[id]?.settings
    }

    /// Whether every currently visible bar shares the same edge and thickness (required for
    /// system Dock parking to stay cleanly hidden underneath).
    var hasUniformVisibleBars: Bool {
        let active = controllers.values.map(\.settings)
        guard let first = active.first else { return false }
        return active.allSatisfy {
            $0.edge == first.edge && abs($0.totalThickness - first.totalThickness) < 0.5
        }
    }

    func sync() {
        guard let delegate else { return }
        var seen: Set<CGDirectDisplayID> = []

        for target in targetScreens {
            let id = target.id
            let effective = settings.effectiveSettings(for: target.key)
            seen.insert(id)
            let controller = controllers[id] ?? {
                let new = BarWindowController(screen: target.screen, settings: effective, delegate: delegate)
                controllers[id] = new
                return new
            }()
            controller.setCoveringParkedDock(coveringParkedDock)
            controller.update(
                items: items(for: id, key: target.key),
                settings: effective,
                screen: target.screen,
                isFullScreen: fullScreenDisplays.contains(id)
            )
            // Also here, not only in `setOverlay`: a display plugged in while the modifiers are
            // held gets its bar built from scratch and would otherwise show nothing.
            controller.content.activity = activity
            controller.content.overlay = overlay
            controller.content.progress = progress
            controller.content.toolboxIndicator = toolboxIndicator
        }

        for (id, controller) in controllers where !seen.contains(id) {
            controller.close()
            controllers.removeValue(forKey: id)
        }

        let nextObstacles = barObstacles
        if nextObstacles != lastObstacles {
            lastObstacles = nextObstacles
            onObstaclesChange?()
        }
    }

    /// Deliberately not part of `sync`, which relays out every bar: these change nothing but what
    /// the cells draw, and they happen every time the user reaches for the modifiers.
    func setOverlay(_ overlay: BarOverlay?) {
        guard overlay != self.overlay else { return }
        self.overlay = overlay
        for controller in controllers.values { controller.content.overlay = overlay }
    }

    func setActivity(_ activity: [pid_t: ActivitySample]) {
        guard activity != self.activity else { return }
        self.activity = activity
        for controller in controllers.values { controller.content.activity = activity }
    }

    /// Rebuilds every cell's icon in place. The items have not changed — only what they are drawn
    /// with — so this is a redraw rather than a `sync`.
    func rebuildIcons() {
        for controller in controllers.values { controller.content.reloadIcons() }
    }

    func setToolboxIndicator(_ indicator: ToolboxIndicator) {
        guard indicator != toolboxIndicator else { return }
        toolboxIndicator = indicator
        for controller in controllers.values { controller.content.toolboxIndicator = indicator }
    }

    func setProgress(_ progress: [String: ProgressReport]) {
        guard progress != self.progress else { return }
        self.progress = progress
        for controller in controllers.values { controller.content.progress = progress }
    }

    /// Reveals every hidden bar, or hides them all if they are already out.
    func toggleReveal() {
        for controller in controllers.values { controller.toggleReveal() }
    }

    /// Where the Apps Menu should open from when a key asked for it rather than a click.
    ///
    /// A hidden bar is revealed first, so the panel does not appear to hang off nothing.
    func appsMenuAnchor() -> (anchor: NSRect, edge: BarEdge, screen: NSScreen, bar: BarContentView)? {
        guard let controller = barsByPreference().first else { return nil }
        controller.reveal()
        return (controller.appsMenuAnchor, controller.settings.edge, controller.screen, controller.content)
    }

    /// Every bar, the one a key should act on first: the bar under the pointer, because with several
    /// displays that is the one the user is looking at; then the bar on the screen with the menu
    /// bar, which is where to go when there is nothing else to go on; then the rest.
    private func barsByPreference() -> [BarWindowController] {
        let pointer = NSEvent.mouseLocation
        let underPointer = controllers.values.first { NSMouseInRect(pointer, $0.screen.frame, false) }
        let menuBar = ScreenMetrics.menuBarScreen.flatMap { screen in
            ScreenMetrics.displayID(of: screen).flatMap { controllers[$0] }
        }
        var ordered: [BarWindowController] = []
        for controller in [underPointer, menuBar].compactMap({ $0 }) + Array(controllers.values)
        where !ordered.contains(where: { $0 === controller }) {
            ordered.append(controller)
        }
        return ordered
    }

    // MARK: - Keyboard

    /// The bar that has the keyboard, if one does.
    private var keyboardBar: BarWindowController? { controllers.values.first(where: \.hasKeyboard) }

    /// The app a bar with the keyboard will give it back to — for the launcher, which takes the
    /// keyboard over when opened from that bar and has to give it back to the same place.
    var keyboardReturnApp: NSRunningApplication? { keyboardBar?.keyboardReturn }

    func activateVisibleSlot(_ slot: Int) -> Bool {
        guard let bar = barsByPreference().first,
              bar.content.items.contains(where: { $0.slotNumber == slot }) else { return false }
        bar.reveal()
        return bar.content.activateVisibleSlot(slot)
    }

    /// Moves focus to a bar, or gives it back if a bar already has it.
    ///
    /// Tries the bars in order of preference, since the first may be unable to take it — put away
    /// by a full-screen app on its display — while another display's bar is sitting there.
    ///
    /// - Parameter fallback: see `BarWindowController.takeKeyboard(returningTo:)`.
    func toggleKeyboard(returningTo fallback: NSRunningApplication?) {
        if let bar = keyboardBar {
            bar.releaseKeyboard(restoringFocus: true)
            return
        }
        for controller in barsByPreference() where controller.takeKeyboard(returningTo: fallback) {
            return
        }
    }

    func launcherBarFrame(for window: NSWindow?) -> NSRect? {
        guard let window else { return nil }
        return controllers.values.first { $0.panel === window }?.shownFrame
    }

    func setCoveringParkedDock(_ covering: Bool) {
        coveringParkedDock = covering
        for controller in controllers.values { controller.setCoveringParkedDock(covering) }
    }

    func reassertWindowOrder() {
        for controller in controllers.values { controller.reassertWindowOrder() }
    }

    func closeAll() {
        for controller in controllers.values { controller.close() }
        controllers.removeAll()
    }
}
