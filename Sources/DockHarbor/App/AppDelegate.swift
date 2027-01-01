import HarborToolboxKit
import AppKit
import TrashKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let persistence = Persistence()
    var settings = Settings()

    var running: RunningAppsService!
    var model: DockModel!
    var coordinator: ScreenCoordinator!
    var systemDock: SystemDockController!
    var statusItem: StatusItemController!
    var trashWatcher: TrashWatcher!
    let trashAlerts = TrashAlertController()
    var isEmptyingTrash = false
    var volumes: VolumeService!
    var badgeService: BadgeService!
    var progressService: ProgressService!
    let fileProgress = FileProgressService()
    var iconOverrides: IconOverrideService!
    let attention = AttentionService()
    let hotKey = GlobalHotKey()
    let rightCommand = RightCommandWatcher()
    let modifiers = ModifierWatcher()
    let activity = ActivityService()
    let stacks = StackMenuController()
    let hiddenApps = HiddenAppsPanelController()
    let catalog = AppCatalogService()
    var recents: RecentAppsService!
    var launcher: LauncherPanelController!
    let termination = TerminationCoordinator()
    private var launchCompleted = false
    private var signalTerminationRequested = false
    let windows = WindowService()
    let recentDocuments = RecentDocumentsService()
    let previews = WindowPreviewService()
    let services = ServicesProvider()
    var fullScreen: FullScreenMonitor!
    var windowInfo: WindowInfoService!
    let windowClearance = WindowClearanceService()
    let spaceWindows = SpaceWindowService()
    let accessoryApps = AccessoryAppsService()
    let updates = UpdateService()
    let preferencesWindow = PreferencesWindowController()
    let onboardingWindow = OnboardingWindowController()
    var store: SettingsStore!
    /// While a shortcut is being recorded, none of ours are registered — otherwise pressing the key
    /// already assigned, to record it again, would fire it instead of reaching the recorder.
    var hotKeysSuspended = false
    /// The last app other than DockHarbor to be in front. Opening an `dockharbor://` URL activates DockHarbor
    /// before the URL arrives, so by then the app the user was in is no longer the frontmost one —
    /// this is the only record of it.
    var lastOtherApp: NSRunningApplication?
    var activationObserver: NSObjectProtocol?
    var dockWorkspaceObservers: [NSObjectProtocol] = []
    var dockScreenObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        trackLastOtherApp()
        settings = persistence.loadSettings()
        // A hand-edited file can turn off both routes to the settings window at once; the UI does
        // not allow it, so put the menu-bar icon back rather than launching unreachable.
        if !settings.hasSettingsRoute { settings.showStatusItem = true }
        // A file written before the Custom design existed has no record of one, though it may well
        // describe a custom bar. Capturing here gives it its Custom tile back on first launch.
        settings.captureCustomDesign()
        // Write it back on first launch so the file exists and can be hand-edited before there is a
        // preferences window.
        persistence.save(settings)

        systemDock = SystemDockController(backupURL: persistence.dockBackupURL)
        systemDock.recoverIfNeeded(wantsSuppression: settings.suppressSystemDock)

        running = RunningAppsService()
        windowClearance.eligiblePIDs = { [weak self] in self?.running.visibleRegularPIDs ?? [] }
        running.accessoryPIDs = { [weak self] in self?.accessoryApps.pids ?? [] }
        model = DockModel(persistence: persistence, running: running, settings: settings)

        recents = RecentAppsService(persistence: persistence)
        let toolbox = HarborToolboxController(host: ToolboxHostContext(root: persistence.directory,
            isInputAuthorized: { [weak self] in self?.windows.isTrusted == true }))
        launcher = LauncherPanelController(catalog: catalog, recents: recents, toolbox: toolbox)
        toolbox.onKeyboardLockChanged = { [weak self] _ in self?.applyHotKeys() }
        toolbox.onShortcutsChanged = { [weak self] in self?.applyHotKeys() }
        launcher.favorites = { [weak self] in self?.model.pinnedAppURLs() ?? [] }
        launcher.onShowSettings = { [weak self] in self?.statusItemDidShowPreferences() }
        catalog.onIconsChanged = { [weak self] in self?.coordinator?.rebuildIcons() }
        catalog.refreshIfStale(maxAge: 0)

        trashWatcher = TrashWatcher()
        trashWatcher.onChange = { [weak self] snapshot in
            self?.model.setTrash(snapshot)
        }
        // TrashKit is a module of its own and knows nothing of `Poll`, so it is paused from here.
        // Not stretched in Low Power Mode: its poll is one `stat`.
        trashWatcher.isPaused = PollGate.shared.isPaused
        PollGate.shared.onChange = { [weak self] in
            self?.trashWatcher.isPaused = PollGate.shared.isPaused
        }
        model.setTrash(trashWatcher.snapshot)

        volumes = VolumeService()
        volumes.onChange = { [weak self] in
            guard let self else { return }
            self.model.setVolumes(self.volumes.volumes, ejecting: self.volumes.ejecting)
        }
        volumes.onMountsChange = { [weak self] in self?.model.rebuild() }

        iconOverrides = IconOverrideService(directory: persistence.iconsURL)
        iconOverrides.onChange = { [weak self] in self?.applyIconOverrides() }
        applyIconOverrides()

        persistence.seedBadgeConfigurationIfMissing()
        badgeService = BadgeService(persistence: persistence)
        badgeService.onChange = { [weak self] in
            guard let self else { return }
            self.model.setBadges(self.badgeService.counts)
        }
        applyBadgeTracking()
        model.setBadges(badgeService.counts)

        attention.onChange = { [weak self] in
            guard let self else { return }
            self.model.setAttention(self.attention.pids)
        }

        persistence.seedProgressConfigurationIfMissing()
        progressService = ProgressService(persistence: persistence)
        progressService.runningPlayers = { [weak self] in
            Set(self?.running.apps.compactMap(\.bundleIdentifier) ?? [])
        }
        fileProgress.onChange = { [weak self] in
            guard let self else { return }
            self.progressService.fileReports = self.fileProgress.reports
        }

        fullScreen = FullScreenMonitor(windows: windows)
        fullScreen.onChange = { [weak self] in
            guard let self else { return }
            self.applyDockRequest()
            self.refresh()
        }

        windowInfo = WindowInfoService(windows: windows)
        windowInfo.onChange = { [weak self] in
            guard let self else { return }
            self.model.setWindows(self.windowInfo.windowsByPID)
            self.model.setUnresponsive(self.windowInfo.unresponsivePIDs)
            self.attention.setDialogPIDs(self.windowInfo.dialogPIDs)
            self.fullScreen.setSweepDisplays(self.windowInfo.fullScreenByPID)
        }
        windowInfo.onSheet = { [weak self] pid in self?.attention.noteSheet(pid: pid) }
        windowInfo.onWindowGeometryChange = { [weak self] pid in
            self?.windowClearance.noteGeometryChange(pid: pid)
        }
        windowInfo.offSpacePIDs = { [weak self] in Set(self?.spaceWindows.countsByPID.keys ?? [:].keys) }
        windowInfo.accessoryPIDs = { [weak self] in self?.accessoryApps.pids ?? [] }
        accessoryApps.hasMinimisedWindow = { [weak self] pid in
            self?.windows.hasMinimisedWindow(pid: pid) ?? false
        }
        accessoryApps.onChange = { [weak self] in
            guard let self else { return }
            // The running list decides whether there is a tile; the window sweep fills it in. An
            // agent that has just opened a window is in neither yet, so both are told.
            self.running.refresh()
            self.windowInfo.refresh()
        }
        spaceWindows.onChange = { [weak self] in
            guard let self else { return }
            self.model.setOffSpaceWindows(self.spaceWindows.countsByPID)
            // A window that has just appeared on another Space may be reachable through the app's
            // focused-window attribute, which the sweep only asks about for these apps.
            self.windowInfo.refresh()
        }
        model.setOffSpaceWindows(spaceWindows.countsByPID)
        model.setWindows(windowInfo.windowsByPID)
        model.onActivationIntent = { [weak self] in self?.windows.invalidateActivationRequest() }
        model.cycleWindows = { [weak self] pid, offset in
            self?.windows.cycleWindow(pid: pid, by: offset) ?? false
        }
        model.raiseWindow = { [weak self] reference in self?.windows.raiseWindow(reference) ?? false }
        model.toggleWindow = { [weak self] reference in
            guard let self, self.windows.toggleWindow(reference) else { return false }
            let pid = reference.pid
            // Coalesce with any incoming `didActivateApplicationNotification` instead of firing
            // a redundant per-PID AX refresh on the main thread.
            self.windowInfo.scheduleRefresh(pid: pid)
            return true
        }
        model.closeWindow = { [weak self] reference in self?.windows.closeWindow(reference) ?? false }
        model.hasWindowInformation = { [weak self] in self?.windows.isTrusted ?? false }

        coordinator = ScreenCoordinator(settings: settings, delegate: self)
        toolbox.onIndicatorChanged = { [weak self] indicator in self?.coordinator.setToolboxIndicator(indicator) }
        coordinator.onObstaclesChange = { [weak self] in
            guard let self else { return }
            self.windowClearance.obstacles = self.coordinator.barObstacles
            self.applyDockRequest()
        }
        // After the coordinator, not before: this is the one callback that reaches it directly.
        progressService.onChange = { [weak self] in
            guard let self else { return }
            self.coordinator.setProgress(self.settings.showProgress ? self.progressService.reports : [:])
        }
        model.onChange = { [weak self] in self?.refresh() }
        modifiers.onChange = { [weak self] held in
            guard let self else { return }
            // Sampling starts with the chord and stops with it, so nothing is measured while
            // nobody is looking.
            self.activity.setEnabled(held == .activity, pids: self.model.items.compactMap(\.pid))
            self.coordinator.setActivity(self.activity.samples)
            self.coordinator.setOverlay(held)
        }
        activity.onChange = { [weak self] in
            guard let self else { return }
            self.coordinator.setActivity(self.activity.samples)
        }

        store = SettingsStore(settings)
        store.onChange = { [weak self] updated in self?.apply(updated) }

        services.pin = { [weak self] url in self?.model.pin(url: url, atVisualIndex: nil) ?? false }
        NSApp.servicesProvider = services
        // Tells the pasteboard server to re-read our `NSServices` now, rather than whenever it next
        // gets round to scanning. Without it a fresh build's service can take minutes to appear.
        NSUpdateDynamicServices()

        statusItem = StatusItemController(delegate: self, updates: updates)

        applyStatusItem()
        observeDockEnvironment()
        applyDockRequest()
        applyHotKeys()
        applyWindowTracking()
        applyProgressTracking()
        applyAccessoryTracking()
        applyWindowClearance()
        refresh()
        updates.start()

        if !settings.hasCompletedOnboarding { presentOnboarding() }
        // Last, so a Shortcuts action that launched us waits until there is a bar to act on.
        ScriptRunner.perform = { [weak self] command in self?.run([command]) }
        launchCompleted = true
        if signalTerminationRequested { requestSignalTermination() }
    }

    private func presentOnboarding() {
        onboardingWindow.show { [weak self] hideDock, reserveSpace in
            guard let self else { return }
            var updated = self.settings
            updated.hasCompletedOnboarding = true
            updated.suppressSystemDock = hideDock
            updated.reserveScreenSpace = reserveSpace
            self.apply(updated)
        }
    }

    /// Someone has re-opened us. Most often that is a click on our own cell: an agent has no Dock
    /// tile, so `Settings.showAccessoryApps` giving us one is the only way this gets sent by a user
    /// — and `NSWorkspace.openApplication` on an already-running agent otherwise does nothing
    /// visible. Answering it here rather than in the model keeps one implementation for every
    /// sender, including `open` from a shell.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        windows.raiseOwnFrontWindow()
        return true
    }

    /// `dockharbor://` URLs — see `ScriptCommand`. Anything else that arrives here, such as a file
    /// dropped on the app in Finder, is not something the bar was asked to do and is ignored.
    ///
    /// LaunchServices makes DockHarbor active to deliver a URL, so afterwards the front goes back to the
    /// app the user was in: moving the bar from a script must not take the keyboard away from what
    /// you were typing into — nor must a URL that was refused. The commands that are *for* the
    /// keyboard keep it, and are told where it goes when they are done.
    func application(_ application: NSApplication, open urls: [URL]) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let commands = urls.filter { $0.scheme?.lowercased() == ScriptCommand.scheme }.compactMap { url in
            switch ScriptCommand.parse(url, home: home) {
            case .success(let command): return command
            // Logged rather than shown: the sender is usually a script with nobody watching, and
            // an alert would steal focus from whatever the person is actually doing.
            case .failure(let error):
                NSLog("DockHarbor: ignored \(url.absoluteString) — \(error)")
                return nil
            }
        }
        run(commands)
    }

    /// Carries out commands from a URL or a Shortcuts action. A Shortcuts action runs with DockHarbor in
    /// the background, so there the front is never taken and nothing needs giving back.
    private func run(_ commands: [ScriptCommand]) {
        guard !termination.isTerminating else { return }
        let returnTo = lastOtherApp
        for command in commands { perform(command, returningTo: returnTo) }
        if !commands.contains(where: \.takesKeyboard), NSApp.isActive, let returnTo, !returnTo.isTerminated {
            returnTo.activate()
        }
    }

    private func perform(_ command: ScriptCommand, returningTo returnTo: NSRunningApplication?) {
        if let updated = command.applied(to: settings) {
            apply(updated)
            return
        }
        switch command {
        case .reveal: coordinator.toggleReveal()
        case .appsMenu: toggleAppsMenu(returningTo: returnTo)
        case .focus: toggleBarKeyboard(returningTo: returnTo)
        case .settings: statusItemDidShowPreferences()
        case .pin(let targets):
            for url in targets.compactMap(location) { model.pin(url: url, atVisualIndex: nil) }
        case .unpin(let targets):
            for url in targets.compactMap(location) { model.unpin(url: url) }
        case .edge, .autohide, .design:
            break
        }
    }

    /// Where a script's target is on this Mac: as given for a path, or wherever LaunchServices
    /// says the app is installed.
    private func location(of target: ScriptCommand.Target) -> URL? {
        switch target {
        case .path(let url): return url
        case .app(let bundleID):
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            if url == nil { NSLog("DockHarbor: no app with the bundle identifier \(bundleID)") }
            return url
        }
    }

    func requestSignalTermination() {
        guard !termination.isTerminating else { return }
        guard launchCompleted else { signalTerminationRequested = true; return }
        beginTermination()
        NSApp.terminate(nil)
    }

    private func beginTermination() {
        termination.begin { completion in
            systemDock?.beginTermination()
            for observer in dockWorkspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            dockWorkspaceObservers.removeAll()
            if let dockScreenObserver { NotificationCenter.default.removeObserver(dockScreenObserver) }
            dockScreenObserver = nil
            fullScreen?.onChange = nil

            // Release global input before the Dock's potentially blocking preference I/O.
            launcher?.toolbox?.prepareForShutdown()
            hotKey.unregisterAll()
            rightCommand.stop()
            modifiers.setChords([:])
            systemDock?.restoreNow()

            if let toolbox = launcher?.toolbox { toolbox.shutdown(completion: completion) }
            else { completion() }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        beginTermination()
        return termination.reply()
    }

    func applicationWillTerminate(_ notification: Notification) {
        termination.willTerminate()
        // Retry a failed restoration while the independent deadline remains armed.
        systemDock?.restoreNow()
        trashWatcher?.stop()
        running?.stop()
        badgeService?.stop()
        iconOverrides?.stop()
        progressService?.stop()
        fileProgress.stop()
        spaceWindows.stop()
        accessoryApps.stop()
        windowClearance.stop()
        windowInfo?.stopObserving()
        activity.setEnabled(false)
        hiddenApps.close()
        coordinator?.closeAll()
    }

    func refresh() {
        guard !termination.isTerminating else { return }
        launcher.source = settings.appsMenuSource
        launcher.showsSystemItems = settings.showSystemItems
        // Only the folders actually on the bar are watched: a folder with no cell has nowhere to
        // draw a bar, so watching it would be work for nothing. See `FileProgressService`.
        fileProgress.folders = settings.showProgress
            ? model.items.compactMap { item in
                guard case .folder(let url) = item.kind else { return nil }
                return url
            }
            : []
        coordinator.setProgress(settings.showProgress ? progressService.reports : [:])
        coordinator.settings = settings
        coordinator.items = model.items
        coordinator.fullScreenDisplays = fullScreen.fullScreenDisplays
        coordinator.sync()
        hiddenApps.update(items: model.overflowItems, appearance: settings.appearance.nsAppearance)
        windowClearance.obstacles = coordinator.barObstacles
    }

    func apply(_ newSettings: Settings) {
        guard !termination.isTerminating else { return }
        hiddenApps.close()
        settings = newSettings
        // Before saving: a bar that is none of the shipped designs *is* the Custom one, and this is
        // the single funnel every change comes through, so it is the one place that has to notice.
        settings.captureCustomDesign()
        persistence.save(settings)
        store?.sync(settings)
        // Before the rebuild: switching the feature on has to put the agents into the running list
        // first, or the rebuild it triggers would draw the bar as it was and wait for the next scan.
        applyAccessoryTracking()
        model.settings = settings          // triggers a rebuild, which calls refresh()
        applyStatusItem()
        applyDockRequest()
        applyHotKeys()
        applyWindowTracking()
        applyProgressTracking()
        applyBadgeTracking()
        applyWindowClearance()
        refresh()
    }

    private func applyStatusItem() {
        statusItem.setVisible(settings.showStatusItem)
    }

    func applyHotKeys() {
        guard !termination.isTerminating else { return }
        // Nothing to watch for unless at least one overlay is switched on, so the poll stops with
        // the last of them. Outside the suspension: holding the chord while recording should still
        // show which number is which.
        modifiers.setChords(BarOverlay.chords(for: settings))

        let toolbox = launcher?.toolbox
        let requested = toolbox?.nativeShortcuts ?? [:]
        let requestedKeys = Set(requested.values.map(\.combination))
        if store?.toolboxHotKeys != requestedKeys { store?.toolboxHotKeys = requestedKeys }
        guard !hotKeysSuspended, toolbox?.keyboardLocked != true else {
            if launcher?.toolbox?.keyboardLocked == true { modifiers.setChords([:]) }
            hotKey.unregisterAll()
            rightCommand.isEnabled = false
            return
        }
        let reserved = Set(HotKeyRole.allCases.flatMap { settings.hotKeys(for: $0) })
        hotKey.releaseToolboxConflicts(with: reserved)
        hotKey.setReveal(settings.hotKeys(for: .reveal).first) { [weak self] in
            self?.coordinator.toggleReveal()
        }
        hotKey.setSlots(settings.slotHotKeysEnabled ? settings.slotChord.modifiers : nil) { [weak self] slot in
            guard let self else { return }
            if !self.coordinator.activateVisibleSlot(slot) { self.model.activateSlot(slot) }
        }
        hotKey.setFocus(settings.hotKeys(for: .focus).first) { [weak self] in self?.toggleBarKeyboard() }
        // The registerable combinations go to Carbon; the lone right ⌘ is watched for instead.
        // Setting both every time is what makes switching between them a single assignment: each
        // clears itself when the other is chosen.
        hotKey.setAppsMenu(settings.hotKeys(for: .appsMenu).first) { [weak self] in self?.toggleAppsMenu() }
        rightCommand.isEnabled = settings.appsMenuHotKey == .rightCommand
        rightCommand.onTap = { [weak self] in self?.toggleAppsMenu() }
        store?.unavailableHotKeys = hotKey.unavailable
        let plan = ToolboxHotKeyPlan(bindings: requested, reserved: reserved,
                                    system: requested.isEmpty ? [] : SystemShortcuts.enabled())
        let failed = hotKey.setToolbox(plan.registered) { [weak self] id in
            guard let self, !self.hotKeysSuspended, self.launcher.toolbox?.keyboardLocked != true else { return }
            self.launcher.toolbox?.invokeNative(id)
        }
        toolbox?.setUnavailableShortcuts(plan.rejected.union(failed))
    }

    /// Opens the Apps Menu from the keyboard, or closes it if it is already open.
    ///
    /// The same panel the Apps Menu cell opens, anchored the same way, so the key and the click are
    /// the same affordance — and the panel already takes focus into its search field, which is what
    /// makes "press it and start typing" work.
    func toggleAppsMenu(returningTo fallback: NSRunningApplication? = nil) {
        guard !launcher.isVisible else {
            launcher.close()
            return
        }
        // Read before the launcher opens: taking the keyboard from the bar is what makes the bar
        // forget where it came from.
        let returnTo = coordinator.keyboardReturnApp ?? fallback
        guard let (anchor, edge, screen, bar) = coordinator.appsMenuAnchor() else { return }
        // Held open exactly as a click holds it: an auto-hiding bar must not slide away underneath
        // the panel it is anchored to while the user is still typing into it.
        bar.beginInteraction()
        let opened = launcher.toggle(
            anchor: anchor, edge: edge, screen: screen, barFrame: coordinator.launcherBarFrame(for: bar.window), returningTo: returnTo,
            onDismiss: { [weak bar] in bar?.endInteraction() })
        if !opened { bar.endInteraction() }
    }

    /// Moves focus to the bar, or gives it back to the app it came from (§5.27).
    /// - Parameter fallback: where the keyboard goes back to when DockHarbor is already in front for
    ///   some other reason — an `dockharbor://focus` URL, which activated it.
    func toggleBarKeyboard(returningTo fallback: NSRunningApplication? = nil) {
        // From inside the launcher, DockHarbor is already in front: the app to go back to is the one the
        // launcher took the keyboard from, and closing it must not hand the keyboard back on the way.
        let returnTo = launcher.isVisible ? launcher.relinquishKeyboard() : fallback
        coordinator.toggleKeyboard(returningTo: returnTo)
    }

    private func trackLastOtherApp() {
        let front = NSWorkspace.shared.frontmostApplication
        if front != .current { lastOtherApp = front }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let app, app != .current else { return }
                self?.lastOtherApp = app
                self?.windowClearance.noteGeometryChange(pid: app.processIdentifier)
            }
        }
    }

    /// A file appearing in `Icons/` has to reach the cells, and the cells are rebuilt from the
    /// model — so the icons are pushed to the renderer and the bar is told to lay out again.
    private func applyIconOverrides() {
        IconService.shared.setOverrides(iconOverrides.files, forceRefresh: true)
        coordinator?.rebuildIcons()
        launcher?.refreshIcons()
    }

    private func applyProgressTracking() {
        progressService.isEnabled = settings.showProgress
        progressService.tracksMedia = settings.tracksMediaProgress
        if !settings.showProgress { fileProgress.stop() }
    }

    /// Both the Dock's tiles and user-configured badge commands stop when badges are hidden so the
    /// bar incurs zero background wakeups; turning badges back on runs an immediate tick.
    private func applyBadgeTracking() {
        badgeService.isEnabled = settings.showBadges
        badgeService.readsDockBadges = settings.showBadges
    }

    /// Only one mode needs to know which display each window is on, and it costs an Accessibility
    /// read per window to find out. Setting it re-sweeps, so it is applied alongside the other
    /// settings rather than from `refresh`, which also runs on every window change.
    private func applyWindowTracking() {
        windowInfo.tracksDisplays = settings.needsPerDisplayWindows
    }

    private func applyWindowClearance() {
        windowClearance.isEnabled = settings.keepWindowsClearOfBar
        windowClearance.obstacles = coordinator?.barObstacles ?? [:]
    }

    /// Menu-bar apps are scanned for, and admitted to the bar, only while the feature is on.
    ///
    /// Both switches are set from the same expression so they can never disagree: a pid in the
    /// running list that the window sweep does not track would be a tile that never learns how many
    /// windows it has.
    private func applyAccessoryTracking() {
        // The flag before the scan: the scan announces its result, and an announcement that arrived
        // while the running list was still refusing agents would be a rebuild that drew nothing.
        running.includesAccessory = settings.tracksAccessoryApps
        accessoryApps.isEnabled = settings.tracksAccessoryApps
    }

    /// The reservation is a system-wide setting, sized to the bar, which is the same thickness on
    /// every display.
    ///
    /// It is dropped while the bar auto-hides. The parked Dock is out of sight only while the bar
    /// covers it, and a bar that slides away has no business holding space open anyway — the system
    /// Dock gives its space back when it auto-hides, too.
    private func applyDockRequest() {
        guard !termination.isTerminating else { return }
        let primary = coordinator?.menuBarDisplaySettings ?? settings
        let visibleFullScreen: Bool
        if settings.screenMode == .menuBarScreen {
            let mainID = ScreenMetrics.menuBarScreen.flatMap { ScreenMetrics.displayID(of: $0) }
            visibleFullScreen = mainID.map { fullScreen.fullScreenDisplays.contains($0) } ?? false
        } else {
            visibleFullScreen = !fullScreen.fullScreenDisplays.isEmpty
        }
        let barMayHide = primary.autohide || (visibleFullScreen && primary.fullScreenBehavior != .show)
        let uniformCoverage = coordinator.map { $0.menuBarDisplaySettings != nil && $0.hasUniformVisibleBars } ?? true
        let limitation = DockReservationPolicy.limitation(
            screenMode: settings.screenMode, displayCount: NSScreen.screens.count,
            thickness: primary.totalThickness, barMayHide: barMayHide)
        let parksDock = settings.suppressSystemDock && settings.reserveScreenSpace && limitation == nil && uniformCoverage
        systemDock.apply(SystemDockController.Request(
            enabled: settings.suppressSystemDock,
            reserveSpace: parksDock,
            edge: primary.edge,
            thickness: primary.totalThickness
        ))
        coordinator?.setCoveringParkedDock(parksDock && systemDock.isEnabled)
    }

    private func observeDockEnvironment() {
        systemDock.onDockRestart = { [weak self] in self?.reassertBarsAfterDockChange() }
        let workspace = NSWorkspace.shared.notificationCenter
        dockWorkspaceObservers.append(workspace.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let isDock = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .bundleIdentifier == "com.apple.dock"
            if isDock {
                MainActor.assumeIsolated { self?.reassertBarsAfterDockChange() }
            }
        })
        dockWorkspaceObservers.append(workspace.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.systemDock.checkAfterWake()
                self?.reassertBarsAfterDockChange()
            }
        })
        dockWorkspaceObservers.append(workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hiddenApps.close()
                self?.windowClearance.scheduleFullSweep()
                self?.reassertBarsAfterDockChange()
            }
        })
        dockScreenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hiddenApps.close()
                self?.applyDockRequest()
                self?.reassertBarsAfterDockChange()
            }
        }
    }

    private func reassertBarsAfterDockChange() {
        guard !termination.isTerminating else { return }
        coordinator?.reassertWindowOrder()
    }
}

