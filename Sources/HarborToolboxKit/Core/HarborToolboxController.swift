import AppKit
import SwiftUI
import ApplicationServices

public enum ToolboxIndicator: Equatable, Sendable { case idle, running, attention, failed }

@MainActor
public final class HarborToolboxController: ObservableObject {
    let registry: ToolboxRegistry
    private let host: ToolboxHostContext
    private let input = InputInterceptHub()
    private lazy var inputCoordinator = ToolboxInputCoordinator(configure: { [weak self] options in
        self?.input.configure(options) ?? false
    })
    let nativeCatalog: ToolboxNativeCatalog
    private let runtime: URL
    private lazy var engine = ManagedProcessEngine(runtimeDirectory: runtime,
        ptyHelper: Bundle.main.executableURL, onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        })
    private var refreshTimer: Timer?
    private var visible = false
    private var refreshInFlight = false
    private var refreshPending = false
    private var shuttingDown = false
    private var handledCompletions: [String: UUID] = [:]
    private let syncID = "__dockharbor_path_sync"
    @Published private(set) var trialID: String?
    @Published private(set) var trialSnapshot: ToolProcessSnapshot?
    private var retiredTrials: [String: Bool] = [:]
    var trialRunning: Bool { trialID != nil && (trialSnapshot?.state.active ?? true) }
    private var modalCount = 0
    private var pin = false
    private var lastIndicator: ToolboxIndicator = .idle

    @Published public private(set) var keyboardLocked = false
    @Published private var nativeActivities: [String: ToolboxActivity] = [:]
    @Published public private(set) var unavailableShortcutIDs: Set<String> = []
    @Published var settings: ToolboxSettings
    @Published private(set) var tools: [CLIToolManifest] = []
    @Published var selectedID: String?
    @Published private(set) var snapshots: [String: ToolProcessSnapshot] = [:]
    @Published public var query = ""
    @Published public var runningOnly = false
    @Published public var isEditingWall = false {
        didSet { if !isEditingWall { activeTileDragID = nil } }
    }
    @Published public var isShowingCatalog = false
    @Published private(set) var activeTileDragID: String?
    public var isDraggingTile: Bool { activeTileDragID != nil }
    @Published var message: String?
    @Published var editing: CLIToolManifest?
    @Published private(set) var syncingPath = false
    @Published var parameterValues: [String: String] = [:]
    @Published var command = ""
    public var onKeyboardLockChanged: ((Bool) -> Void)?
    public var onShortcutsChanged: (() -> Void)?
    public var onPinChanged: ((Bool) -> Void)?
    public var onIndicatorChanged: ((ToolboxIndicator) -> Void)? { didSet { onIndicatorChanged?(lastIndicator) } }
    public var isPinned: Bool { pin }
    public var isPresentingModal: Bool { modalCount > 0 || isShowingCatalog || isDraggingTile }

    public convenience init(root: URL) { self.init(host: ToolboxHostContext(root: root)) }

    public init(host: ToolboxHostContext) {
        self.host = host
        registry = ToolboxRegistry(root: host.root)
        runtime = host.runtimeDirectory
        settings = registry.loadSettings()
        nativeCatalog = ToolboxNativeCatalog(definitions: ToolboxToolDefinition.registered)
        registry.onError = { [weak self] error in self?.message = error }
        registry.onChange = { [weak self] in self?.reloadTools() }
        reloadTools()
        registry.start()
        nativeCatalog.context = { [weak self] id in self?.nativeContext(for: id) }
        nativeCatalog.onChange = { [weak self] in self?.nativeChanged() }
        inputCoordinator.onLost = { [weak self] ids, expired in
            guard let self else { return }
            self.nativeCatalog.inputLost(ids)
            if !expired { self.message = String(localized: "Input interception unavailable") }
        }
        input.onFailure = { [weak self] in self?.inputCoordinator.failed() }
        input.onLockExpired = { [weak self] in self?.inputCoordinator.lockExpired() }
        nativeCatalog.restoreConfiguredTools()
        _ = engine
    }

    func reloadTools() {
        var updated = registry.load(previous: tools)
        let order = settings.order
        updated.sort { a, b in
            let i = order.firstIndex(of: a.id) ?? Int.max
            let j = order.firstIndex(of: b.id) ?? Int.max
            return i == j ? a.title.localizedStandardCompare(b.title) == .orderedAscending : i < j
        }
        tools = updated
    }

    var displayTools: [CLIToolManifest] {
        tools + snapshots.values.filter { snapshot in snapshot.manifest.id != syncID && !tools.contains(where: { $0.id == snapshot.manifest.id }) }
            .map(\.manifest).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    var filteredTools: [CLIToolManifest] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return displayTools.filter { tool in
            (!runningOnly || snapshots[tool.id]?.state.active == true) &&
            (term.isEmpty || tool.title.localizedCaseInsensitiveContains(term) || tool.executable.localizedCaseInsensitiveContains(term))
        }
    }
    var selectedTool: CLIToolManifest? { displayTools.first { $0.id == selectedID } }
    var directory: URL { registry.directory }

    public func openConfigurationFolder() { NSWorkspace.shared.open(directory) }
    var isSyncing: Bool { syncingPath }
    func select(_ id: String) {
        selectedID = id
        parameterValues = [:]
        command = ""
        if let tool = selectedTool {
            for parameter in tool.parameters {
                parameterValues[parameter.id] = parameter.defaultValue == "$CLIPBOARD"
                    ? "" : parameter.defaultValue ?? (parameter.options?.first ?? "")
            }
        }
        refresh()
    }

    public func setPanelVisible(_ visible: Bool) {
        guard !shuttingDown, self.visible != visible else { return }
        self.visible = visible
        if visible { refresh() }
        else {
            refreshTimer?.invalidate(); refreshTimer = nil
            endTrial()
            isEditingWall = false
            isShowingCatalog = false
            activeTileDragID = nil
            setPinned(false)
            // Release large log strings while retaining aggregate status.
            snapshots = snapshots.mapValues { value in
                var copy = value
                copy.log = ""
                copy.stdout = ""
                return copy
            }
            refresh()
        }
    }

    private func updateRefreshTimer() {
        let wants = visible && (trialRunning || snapshots.values.contains { $0.state.active && $0.state != .orphaned })
        if wants, refreshTimer == nil {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        } else if !wants { refreshTimer?.invalidate(); refreshTimer = nil }
    }

    private func refresh() {
        guard !shuttingDown else { return }
        if refreshInFlight { refreshPending = true; return }
        refreshInFlight = true
        engine.requestSnapshots(logFor: trialID ?? (visible ? selectedID : nil)) { [weak self] values in
            Task { @MainActor in self?.applySnapshots(values) }
        }
    }

    private func applySnapshots(_ fresh: [String: ToolProcessSnapshot]) {
        refreshInFlight = false
        guard !shuttingDown else { return }
        if let trialID, let result = fresh[trialID] { trialSnapshot = result }
        for (id, forgetting) in Array(retiredTrials) {
            if forgetting && fresh[id] == nil {
                retiredTrials.removeValue(forKey: id)
            } else if !forgetting, let snapshot = fresh[id], !snapshot.state.active {
                retiredTrials[id] = true
                engine.forget(id)
            }
        }
        let regular = fresh.filter { $0.key != trialID && retiredTrials[$0.key] == nil }
        for (id, snapshot) in regular {
            if let runID = snapshot.runID, !snapshot.state.active, handledCompletions[id] != runID {
                handledCompletions[id] = runID
                if id == syncID {
                    syncingPath = false
                    if snapshot.state == .completed,
                       let marker = snapshot.stdout.range(of: "__DOCKHARBOR_PATH__=", options: .backwards) {
                        let value = snapshot.stdout[marker.upperBound...].split(separator: "\n").first.map(String.init) ?? ""
                        if !value.isEmpty {
                            settings.path = value
                            saveSettings()
                            message = String(localized: "PATH synchronized")
                        }
                    } else { message = snapshot.message ?? String(localized: "PATH synchronization failed") }
                } else if snapshot.manifest.lifecycle == .oneshot, snapshot.state == .completed {
                    if snapshot.manifest.outputMode == .clipboard {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(snapshot.stdout, forType: .string)
                        message = String(localized: "Output copied")
                    } else if snapshot.manifest.outputMode == .toast {
                        message = String(localized: "Command completed")
                    }
                }
            }
        }
        snapshots = regular.mapValues { value in
            var copy = value
            if !visible || value.manifest.id != selectedID { copy.log = ""; copy.stdout = "" }
            return copy
        }
        if selectedID == nil, let first = filteredTools.first {
            selectedID = first.id
            parameterValues = [:]
            for parameter in first.parameters {
                parameterValues[parameter.id] = parameter.defaultValue == "$CLIPBOARD"
                    ? "" : parameter.defaultValue ?? (parameter.options?.first ?? "")
            }
        }
        updateRefreshTimer()
        updateIndicator()
        if refreshPending {
            refreshPending = false
            refresh()
        }
    }

    private func updateIndicator() {
        let states = snapshots.values.filter { $0.manifest.id != syncID }.map(\.state)
        let native = nativeCatalog.definitions.filter(\.reportsActivity).map { nativeCatalog.activity(for: $0.id) }
        let result: ToolboxIndicator = states.contains(where: { [.failed, .crashed, .orphaned].contains($0) }) ? .failed
            : native.contains(.attention) || native.contains(.busy) || states.contains(.starting) || states.contains(.stopping) ? .attention
            : states.contains(where: \.active) || native.contains(.active) ? .running : .idle
        if result != lastIndicator { lastIndicator = result; onIndicatorChanged?(result) }
    }

    public func setPinned(_ value: Bool) {
        guard pin != value else { return }
        pin = value
        onPinChanged?(value)
        objectWillChange.send()
    }

    func saveSettings() {
        do { try registry.saveSettings(settings) } catch { message = error.localizedDescription }
    }

    private func nativeContext(for id: String) -> ToolboxToolContext {
        ToolboxToolContext(
            read: { [weak self] key in self?.settings.nativeOptions[id]?[key] },
            write: { [weak self] key, value in
                guard let self else { return }
                self.settings.nativeOptions[id, default: [:]][key] = value
                self.saveSettings()
            },
            activity: { [weak self] in self?.nativeCatalog.activity(for: id) ?? .idle },
            changed: { [weak self] in self?.nativeCatalog.didChange(id) },
            updateOptions: { [weak self] in self?.nativeCatalog.updateOptions(id) },
            invoke: { [weak self] in self?.invokeNative(id) },
            claimInput: { [weak self] options in self?.inputCoordinator.claim(id, options) ?? false },
            releaseInput: { [weak self] in self?.inputCoordinator.release(id) },
            isInputAuthorized: { [weak self] in self?.host.isInputAuthorized() ?? false },
            requestInputAuthorization: { [weak self] in self?.host.requestInputAuthorization() },
            report: { [weak self] in self?.message = $0 })
    }

    private func nativeChanged() {
        let activities = Dictionary(uniqueKeysWithValues: nativeCatalog.definitions.map {
            ($0.id, nativeCatalog.activity(for: $0.id))
        })
        if nativeActivities != activities { nativeActivities = activities }
        let blocked = nativeCatalog.definitions.contains {
            $0.suppressesHotKeys && nativeCatalog.activity(for: $0.id).isActive
        }
        if keyboardLocked != blocked {
            keyboardLocked = blocked
            if !shuttingDown { onKeyboardLockChanged?(blocked) }
        }
        updateIndicator()
    }

    func activity(for id: String) -> ToolboxActivity { nativeActivities[id] ?? .idle }

    public func invokeNative(_ id: String) {
        guard !shuttingDown else { return }
        nativeCatalog.invoke(id)
    }

    func nativeOptions(for tool: ToolboxToolDefinition) -> AnyView? {
        tool.options(nativeContext(for: tool.id))
    }

    func requestPermission() { host.requestInputAuthorization() }

    public var nativeShortcuts: [String: ToolboxShortcut] {
        settings.nativeShortcuts.filter { nativeCatalog.definition($0.key)?.allowsShortcut == true }
    }

    public func setNativeShortcut(_ shortcut: ToolboxShortcut?, for id: String) {
        guard nativeCatalog.definition(id)?.allowsShortcut == true else { return }
        settings.nativeShortcuts[id] = shortcut
        saveSettings()
        onShortcutsChanged?()
    }

    public func setUnavailableShortcuts(_ ids: Set<String>) {
        if unavailableShortcutIDs != ids { unavailableShortcutIDs = ids }
    }

    func start(_ tool: CLIToolManifest) {
        guard !shuttingDown else { return }
        let args = resolvedArguments(tool)
        engine.start(tool, arguments: args, path: settings.path)
    }

    private func resolvedArguments(_ tool: CLIToolManifest, useSelectedValues: Bool = true) -> [String] {
        var values: [String: String] = [:]
        for parameter in tool.parameters {
            let entry = useSelectedValues && tool.id == selectedID ? parameterValues[parameter.id] : nil
            let value = entry ?? parameter.defaultValue ?? (parameter.options?.first ?? "")
            values[parameter.id] = value == "$CLIPBOARD" || (value.isEmpty && parameter.defaultValue == "$CLIPBOARD")
                ? NSPasteboard.general.string(forType: .string) ?? "" : value
        }
        return tool.arguments(values: values)
    }
    func stop(_ id: String) { engine.stop(id) }
    func restart(_ tool: CLIToolManifest) {
        guard !shuttingDown else { return }
        if snapshots[tool.id]?.state.active == true { engine.restart(tool, arguments: resolvedArguments(tool), path: settings.path) }
        else { start(tool) }
    }
    func send() {
        guard let id = selectedID, !command.isEmpty else { return }
        engine.send(command + "\n", to: id); command = ""
    }
    func interrupt() { if let id = selectedID { engine.interrupt(id) } }
    func clear() { if let id = selectedID { engine.clearLog(id); refresh() } }

    func save(_ tool: CLIToolManifest) -> Bool {
        do { try registry.save(tool); reloadTools(); select(tool.id); return true }
        catch { message = error.localizedDescription; return false }
    }
    func remove(_ tool: CLIToolManifest) {
        guard snapshots[tool.id]?.state.active != true else { return }
        do {
            if tools.contains(where: { $0.id == tool.id }) { try registry.remove(tool.id) }
            engine.forget(tool.id)
            reloadTools()
            if selectedID == tool.id { selectedID = nil }
            refresh()
        }
        catch { message = error.localizedDescription }
    }
    public func presentNewCLITool() { edit(CLIToolManifest()) }

    func beginTileDrag(_ id: String) -> Bool {
        guard isEditingWall, isPinned(id), activeTileDragID == nil else { return false }
        activeTileDragID = id
        return true
    }

    func endTileDrag(_ id: String) {
        if activeTileDragID == id { activeTileDragID = nil }
    }

    func dropTile(_ source: String, onto target: String) -> Bool {
        guard isEditingWall, activeTileDragID == source, source != target,
              isPinned(source), isPinned(target) else { return false }
        moveBuiltin(source, to: target)
        return true
    }

    /// Dismisses transient toolbox UI one layer at a time (catalog overlay -> wall edit mode).
    @discardableResult
    public func dismissTransientState() -> Bool {
        if isShowingCatalog {
            isShowingCatalog = false
            return true
        }
        if isEditingWall {
            isEditingWall = false
            return true
        }
        return false
    }

    func edit(_ tool: CLIToolManifest) { modalCount += 1; editing = tool }
    func endEditing() {
        endTrial()
        modalCount = max(0, modalCount - 1)
    }

    func runTrial(_ tool: CLIToolManifest) {
        guard !shuttingDown else { return }
        guard !trialRunning else { return }
        endTrial()
        var temporary = tool
        temporary.id = "__harbor_trial_" + UUID().uuidString
        temporary.restartPolicy = .never
        temporary.outputMode = .drawer
        trialID = temporary.id
        trialSnapshot = nil
        engine.start(temporary, arguments: resolvedArguments(tool, useSelectedValues: false), path: settings.path)
        refresh()
    }

    func stopTrial() { if let trialID { engine.stop(trialID) } }

    func endTrial() {
        guard let id = trialID else { return }
        retiredTrials[id] = false
        engine.stop(id)
        trialID = nil
        trialSnapshot = nil
        // The queue processes stop before this snapshot. Completed results can be discarded;
        // active trials are forgotten on the exit notification.
        refresh()
    }

    func commitPath(_ path: String) {
        guard path != settings.path else { return }
        settings.path = path
        saveSettings()
    }

    func choosePath(directories: Bool, completion: @escaping (String) -> Void) {
        modalCount += 1
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directories
        panel.canChooseFiles = !directories
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] result in
            MainActor.assumeIsolated {
                if result == .OK, let url = panel.url { completion(url.path) }
                self?.modalCount = max(0, (self?.modalCount ?? 1) - 1)
            }
        }
    }
    func syncPath() {
        guard !shuttingDown, !syncingPath else { return }
        syncingPath = true
        var tool = CLIToolManifest(id: syncID, title: "PATH", executable: "/bin/zsh")
        if let user = getpwuid(getuid()), let shell = user.pointee.pw_shell {
            tool.executable = String(cString: shell)
        }
        tool.args = ["-l", "-c", "printf '\\n__DOCKHARBOR_PATH__=%s\\n' \"$PATH\""]
        tool.timeout = 8
        engine.start(tool, arguments: tool.args, path: settings.path)
    }

    var pinnedIDs: Set<String> {
        Set(settings.nativePinnedIDs ?? nativeCatalog.definitions.filter(\.defaultPinned).map(\.id))
    }

    var builtins: [ToolboxToolDefinition] { nativeCatalog.ordered(settings.nativeOrder) }

    var visibleBuiltins: [ToolboxToolDefinition] {
        nativeCatalog.visible(pinned: pinnedIDs, order: settings.nativeOrder, query: query, runningOnly: runningOnly)
    }

    func isPinned(_ id: String) -> Bool { pinnedIDs.contains(id) }

    func setPinned(_ id: String, _ pinned: Bool) {
        guard nativeCatalog.definition(id) != nil else { return }
        var ids = pinnedIDs
        if pinned { ids.insert(id) } else { ids.remove(id) }
        settings.nativePinnedIDs = ids.sorted()
        saveSettings()
    }

    func tileSize(for tool: ToolboxToolDefinition) -> ToolboxTileSize {
        if let stored = settings.nativeTileSizes[tool.id], tool.allowedTileSizes.contains(stored) {
            return stored
        }
        return tool.defaultTileSize
    }

    func setTileSize(_ size: ToolboxTileSize, for id: String) {
        guard let tool = nativeCatalog.definition(id), tool.allowedTileSizes.contains(size) else { return }
        settings.nativeTileSizes[id] = size
        saveSettings()
    }

    func cycleTileSize(for id: String) {
        guard let tool = nativeCatalog.definition(id), !tool.allowedTileSizes.isEmpty else { return }
        let current = tileSize(for: tool)
        let index = tool.allowedTileSizes.firstIndex(of: current) ?? 0
        let next = tool.allowedTileSizes[(index + 1) % tool.allowedTileSizes.count]
        setTileSize(next, for: id)
    }

    func quickPresets(for tool: ToolboxToolDefinition) -> [ToolboxQuickPreset] {
        tool.quickPresets(nativeContext(for: tool.id))
    }

    public func resetWallLayout() {
        settings.nativeOrder = []
        settings.nativeTileSizes = [:]
        settings.nativePinnedIDs = nil
        saveSettings()
    }

    func moveBuiltin(_ id: String, by delta: Int) {
        let ids = builtins.filter { pinnedIDs.contains($0.id) }.map(\.id)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + delta) else { return }
        moveBuiltin(id, to: ids[index + delta])
    }

    func moveBuiltin(_ id: String, to target: String) {
        var ordered = builtins.map(\.id)
        guard id != target, pinnedIDs.contains(id), pinnedIDs.contains(target),
              let source = ordered.firstIndex(of: id), let destination = ordered.firstIndex(of: target) else { return }
        ordered.remove(at: source)
        ordered.insert(id, at: destination)
        // Preserve order information for tools unavailable in this build.
        let unknown = settings.nativeOrder.filter { nativeCatalog.definition($0) == nil }
        settings.nativeOrder = ordered + unknown
        saveSettings()
    }

    func moveSelected(by delta: Int) {
        guard let id = selectedID, let index = tools.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + delta
        guard tools.indices.contains(destination) else { return }
        var ids = tools.map(\.id)
        ids.swapAt(index, destination)
        settings.order = ids
        saveSettings()
        reloadTools()
    }

    public func makePanelView() -> NSView {
        let view = NSHostingView(rootView: ToolboxPanelView(controller: self))
        // The launcher owns the viewport. SwiftUI's content-driven size constraints must not
        // influence the window geometry, especially while the toolbox page is hidden.
        view.sizingOptions = []
        return view
    }
    public func makeSettingsView(shortcutEditor: ((String) -> AnyView)? = nil) -> some View {
        ToolboxSettingsView(controller: self, shortcutEditor: shortcutEditor)
    }

    public func prepareForShutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        visible = false
        refreshTimer?.invalidate(); refreshTimer = nil
        inputCoordinator.shutdown()
        keyboardLocked = false
        registry.stop()
        nativeCatalog.shutdown()
    }

    public func shutdown(completion: @escaping @Sendable () -> Void) {
        prepareForShutdown()
        engine.shutdown(completion: completion)
    }
}
