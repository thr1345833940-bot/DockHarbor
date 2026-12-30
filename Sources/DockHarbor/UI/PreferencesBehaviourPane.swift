import AppKit
import SwiftUI

// MARK: - Behaviour

/// How the bar acts: the Apps Menu, hiding, shortcuts, displays and full screen.
struct BehaviourPane: View {
    @Bindable var store: SettingsStore
    weak var actions: (any PreferencesActions)?

    var displaysOnly = false

    @State private var accessibility = PermissionsService.accessibilityStatus
    @State private var screenRecording = PermissionsService.screenRecordingStatus
    /// Read on appear and after each recording, since they can change in System Settings while this
    /// window is open.
    @State private var systemShortcuts: Set<KeyCombination> = []
    /// Why the key just pressed at a recorder was refused. Only while that recorder is listening.
    @State private var refusals: [HotKeyRole: HotKeyProblem] = [:]
    @State private var connectedDisplays = ScreenMetrics.connectedDisplays()
    @State private var selectedDisplayKey = ""

    private var reservationLimitation: DockReservationPolicy.Limitation? {
        let screens = NSScreen.screens
        let primary: Settings
        if let menuBar = ScreenMetrics.menuBarScreen {
            let key = ScreenMetrics.displayKey(of: menuBar, among: screens)
            primary = settings.effectiveSettings(for: key)
        } else {
            primary = settings
        }
        return DockReservationPolicy.limitation(
            screenMode: settings.screenMode, displayCount: screens.count,
            thickness: primary.totalThickness, barMayHide: primary.autohide)
    }

    private var settings: Settings { store.settings }

    var body: some View {
        Form {
            if !displaysOnly {
                Section {
                    Picker("Shortcut", selection: $store.settings.appsMenuHotKey) {
                        ForEach(AppsMenuHotKey.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if settings.appsMenuHotKey == .custom {
                        LabeledContent("Custom shortcut") {
                            recorder(for: .appsMenu, settings.appsMenuCustomHotKey) {
                                store.settings.appsMenuCustomHotKey = $0
                            }
                        }
                    }
                    hotKeyWarning(for: .appsMenu)
                } header: {
                    HStack {
                        Text("Apps Menu")
                        FooterText(
                            appsMenuHotKeyNote
                        ).helpOnly()
                    }
                }

                Section {
                    Toggle("Hide the bar until the pointer reaches the edge", isOn: $store.settings.autohide)
                    Group {
                        LabeledContent("Reveal after") {
                            HStack {
                                Slider(value: $store.settings.revealDelay, in: 0...1, step: 0.05)
                                Text(String(format: "%.2fs", settings.revealDelay)).monospacedDigit()
                            }
                        }
                        LabeledContent("Hide after") {
                            HStack {
                                Slider(value: $store.settings.hideDelay, in: 0.1...2, step: 0.05)
                                Text(String(format: "%.2fs", settings.hideDelay)).monospacedDigit()
                            }
                        }
                        Toggle("Reveal with a shortcut", isOn: $store.settings.revealHotKeyEnabled)
                        if settings.revealHotKeyEnabled {
                            LabeledContent("Shortcut") {
                                recorder(for: .reveal, settings.revealHotKey) {
                                    store.settings.revealHotKey = $0
                                }
                            }
                            hotKeyWarning(for: .reveal)
                        }
                    }
                    .disabled(!settings.autohide)
                } header: {
                    Text("Auto-hide")
                }

                Section {
                    Toggle("Move focus to the bar with a shortcut", isOn: $store.settings.focusHotKeyEnabled)
                    if settings.focusHotKeyEnabled {
                        LabeledContent("Shortcut") {
                            recorder(for: .focus, settings.focusHotKey) {
                                store.settings.focusHotKey = $0
                            }
                        }
                        hotKeyWarning(for: .focus)
                    }
                    Toggle(
                        "Activate the first ten cells with \(settings.slotChord.title)",
                        isOn: $store.settings.slotHotKeysEnabled)
                    if settings.slotHotKeysEnabled {
                        Picker("Keys", selection: $store.settings.slotChord) {
                            ForEach(SlotChord.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                        }
                        hotKeyWarning(for: .slots)
                    }
                    Toggle(
                        "Show processor and memory use while \(BarOverlay.activityChordName) is held",
                        isOn: $store.settings.activityOverlayEnabled)
                } header: {
                    HStack {
                        Text("Keyboard")
                        FooterText(
                            settings.focusHotKeyEnabled ? focusNote : nil,
                            settings.slotHotKeysEnabled ? slotKeyNote : nil,
                            settings.activityOverlayEnabled ? activityNote : nil,
                            choosesHotKeys ? otherAppsNote : nil
                        ).helpOnly()
                    }
                }

                Section {
                    Toggle("Give each window its own button", isOn: $store.settings.separateWindows)
                        .disabled(settings.spanMode != .fullSpan || !settings.drawsLabels)
                        .help(
                            settings.spanMode == .fullSpan
                                ? "One button per window instead of one per app."
                                : "Needs Size set to span the screen edge.")

                    Toggle("Show a preview of the window when hovering", isOn: $store.settings.windowPreviews)
                    Toggle(
                        "Scroll on an app to step through its windows",
                        isOn: $store.settings.scrollStepsWindows
                    )
                    .help("Up for the next window, down for the one before. Needs Accessibility.")
                    Picker("Order apps", selection: $store.settings.sortOrder) {
                        ForEach(SortOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } header: {
                    HStack {
                        Text("Windows")
                        FooterText(
                            settings.windowPreviews && screenRecording != .granted ? previewNote : nil,
                            settings.sortOrder != .manual ? sortOrderNote : nil
                        ).helpOnly()
                    }
                }

            } else {
                Section {
                    Picker("Show the bar on", selection: $store.settings.screenMode) {
                        ForEach(ScreenMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } header: {
                    HStack {
                        Text("Displays")
                        FooterText(settings.screenMode == .perDisplay ? perDisplayNote : nil).helpOnly()
                    }
                }
                perDisplaySection

                Section {
                    Picker("In full screen", selection: $store.settings.fullScreenBehavior) {
                        ForEach(FullScreenBehavior.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .disabled(accessibility != .granted)

                    if accessibility != .granted {
                        PermissionPrompt(
                            message: String(
                                localized: "Detecting full screen needs Accessibility.",
                                comment: "Why the full-screen behaviour needs a permission that isn't granted"
                            )
                        ) {
                            actions?.requestAccessibility()
                            accessibility = PermissionsService.accessibilityStatus
                        }
                    }
                } header: {
                    HStack {
                        Text("Full Screen")
                        FooterText(fullScreenNote).helpOnly()
                    }
                }
                Section {
                    Toggle("Keep windows clear of the bar", isOn: $store.settings.keepWindowsClearOfBar)
                        .help(
                            "Automatically keeps standard windows from overlapping visible bars across every physical and virtual display."
                        )
                    if settings.keepWindowsClearOfBar, accessibility != .granted {
                        PermissionPrompt(
                            message: String(
                                localized: "Keeping windows clear of the bar needs Accessibility.",
                                comment:
                                    "Why keeping windows clear of the bar needs a permission that isn't granted"
                            )
                        ) {
                            actions?.requestAccessibility()
                            accessibility = PermissionsService.accessibilityStatus
                        }
                    }
                    Toggle("Reserve screen space for the bar", isOn: $store.settings.reserveScreenSpace)
                        .disabled(!settings.suppressSystemDock)
                        .help(
                            settings.suppressSystemDock
                                ? "Maximised windows stop short of the bar."
                                : "Only applies while the system Dock is hidden.")
                    if settings.suppressSystemDock && settings.reserveScreenSpace {
                        switch reservationLimitation {
                        case .multipleDisplays:
                            Text(
                                "With multiple displays and the bar on the main display only, DockHarbor hides the system Dock without reserving space."
                            )
                            .foregroundStyle(.secondary)
                        case .thinBar:
                            Text(
                                "This bar is too thin to reliably cover the system Dock. DockHarbor hides it without reserving space."
                            )
                            .foregroundStyle(.secondary)
                        case .hiddenBar:
                            Text("Space is not reserved while the bar auto-hides.")
                                .foregroundStyle(.secondary)
                        case nil:
                            EmptyView()
                        }
                    }
                } footer: {
                    FooterText(
                        String(
                            localized:
                                "Your Dock settings are backed up and restored when DockHarbor quits, including after a crash. Keeping windows clear works across all physical displays and Splits virtual screens; reserving space additionally lets macOS align maximised windows on the system Dock display.",
                            comment: "System Dock preferences footer"))

                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            accessibility = PermissionsService.accessibilityStatus
            screenRecording = PermissionsService.screenRecordingStatus
            if displaysOnly { refreshDisplays() } else { systemShortcuts = SystemShortcuts.enabled() }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
        ) { _ in
            if displaysOnly { refreshDisplays() }
        }
    }

    private var displayChoices: [(key: String, label: String, name: String)] {
        var list = connectedDisplays.map { (key: $0.key, label: $0.summaryLabel, name: $0.name) }
        let liveKeys = Set(list.map(\.key))
        let disconnected = String(
            localized: "Disconnected", comment: "Tag for a saved display not currently connected")
        for key in settings.displayOverrides.keys.sorted() where !liveKeys.contains(key) {
            let name = settings.displayOverrides[key]?.displayName ?? key
            let label = "\(name) (\(disconnected))"
            list.append((key: key, label: label, name: name))
        }
        return list
    }

    private func refreshDisplays() {
        connectedDisplays = ScreenMetrics.connectedDisplays()
        let keys = displayChoices.map(\.key)
        if !keys.contains(selectedDisplayKey) {
            selectedDisplayKey = keys.first ?? ""
        }
    }

    private func displayBinding<Value>(
        for key: String, displayName: String,
        _ keyPath: WritableKeyPath<DisplayOverride, Value?>
    ) -> Binding<Value?> {
        Binding(
            get: { store.settings.displayOverrides[key]?[keyPath: keyPath] },
            set: { newValue in
                var entry = store.settings.displayOverrides[key] ?? DisplayOverride(displayName: displayName)
                entry.displayName = displayName
                entry[keyPath: keyPath] = newValue
                store.settings.setDisplayOverride(entry, for: key)
            }
        )
    }

    @ViewBuilder
    private var perDisplaySection: some View {
        let choices = displayChoices
        if !choices.isEmpty {
            let activeKey =
                choices.contains(where: { $0.key == selectedDisplayKey })
                ? selectedDisplayKey : choices[0].key
            let activeName = choices.first(where: { $0.key == activeKey })?.name ?? activeKey
            let currentOverride = settings.displayOverrides[activeKey]
            let barDisabled = currentOverride?.showBar == false
            let effectiveEdge = currentOverride?.edge ?? settings.edge

            Section {
                Picker(
                    "Display",
                    selection: Binding(
                        get: { activeKey },
                        set: { selectedDisplayKey = $0 }
                    )
                ) {
                    ForEach(choices, id: \.key) { choice in
                        Text(verbatim: choice.label).tag(choice.key)
                    }
                }

                Picker(
                    "Bar on this display",
                    selection: displayBinding(for: activeKey, displayName: activeName, \.showBar)
                ) {
                    Text("Follow Global").tag(Bool?.none)
                    Text("Show").tag(Bool?.some(true))
                    Text("Hide").tag(Bool?.some(false))
                }

                if !barDisabled {
                    Picker(
                        "Position", selection: displayBinding(for: activeKey, displayName: activeName, \.edge)
                    ) {
                        Text("Follow Global").tag(BarEdge?.none)
                        ForEach(BarEdge.allCases, id: \.self) { Text($0.title).tag(BarEdge?.some($0)) }
                    }
                    Picker(
                        "Bar Width",
                        selection: displayBinding(for: activeKey, displayName: activeName, \.spanMode)
                    ) {
                        Text("Follow Global").tag(SpanMode?.none)
                        ForEach(SpanMode.allCases, id: \.self) { Text($0.title).tag(SpanMode?.some($0)) }
                    }
                    Picker(
                        "Bar Height",
                        selection: displayBinding(for: activeKey, displayName: activeName, \.barSize)
                    ) {
                        Text("Follow Global").tag(BarSize?.none)
                        ForEach(BarSize.allCases, id: \.self) { Text($0.title).tag(BarSize?.some($0)) }
                    }
                    Picker(
                        "Button Style",
                        selection: displayBinding(for: activeKey, displayName: activeName, \.itemStyle)
                    ) {
                        Text("Follow Global").tag(BarItemStyle?.none)
                        ForEach(BarItemStyle.allCases, id: \.self) {
                            Text($0.title).tag(BarItemStyle?.some($0))
                        }
                    }
                    .disabled(effectiveEdge.isVertical)
                    Picker(
                        "Auto-Hide",
                        selection: displayBinding(for: activeKey, displayName: activeName, \.autohide)
                    ) {
                        Text("Follow Global").tag(Bool?.none)
                        Text("Off").tag(Bool?.some(false))
                        Text("On").tag(Bool?.some(true))
                    }
                    Picker(
                        "Windows shown",
                        selection: displayBinding(for: activeKey, displayName: activeName, \.onlyOwnWindows)
                    ) {
                        Text("Follow Global").tag(Bool?.none)
                        Text("All Displays").tag(Bool?.some(false))
                        Text("Each Display's Own Windows").tag(Bool?.some(true))
                    }
                }

                LabeledContent("Display Override") {
                    Text(
                        currentOverride == nil
                            ? String(localized: "Follow Global") : String(localized: "Overridden")
                    ).foregroundStyle(.secondary)
                }
                if currentOverride != nil {
                    Button("Reset This Display") {
                        store.settings.setDisplayOverride(nil, for: activeKey)
                        refreshDisplays()
                    }
                }
            } header: {
                HStack {
                    Text("Per-Display Settings")
                    FooterText(perDisplayOverridesNote).helpOnly()
                }
            }
        }
    }

    private let perDisplayOverridesNote = String(
        localized: """
            Customize physical displays and Splits virtual screens independently. Any option left on \
            Follow Global uses your main settings, and each screen restores its own profile when \
            connected or split.
            """,
        comment: "Footer under per-display overrides in Behaviour preferences")

    private var hotKeyReview: HotKeyReview {
        HotKeyReview(
            settings: settings, system: systemShortcuts, unavailable: store.unavailableHotKeys, toolbox: store.toolboxHotKeys)
    }

    private func recorder(
        for role: HotKeyRole,
        _ combination: KeyCombination?,
        record: @escaping (KeyCombination) -> Void
    ) -> some View {
        ShortcutRecorder(
            combination: combination,
            check: { candidate in
                // Asked afresh for each key, against the settings and the system as they are now.
                HotKeyReview(settings: store.settings, system: SystemShortcuts.enabled(), toolbox: store.toolboxHotKeys)
                    .refusal(of: candidate, for: role)
            },
            onRecord: record,
            onRefuse: { refusals[role] = $0 },
            onRecordingChange: { recording in
                actions?.setHotKeysSuspended(recording)
                if !recording { systemShortcuts = SystemShortcuts.enabled() }
            }
        )
        // Its own width, like every other control here, rather than the whole trailing column.
        .fixedSize()
    }

    /// Whether any shortcut beyond the defaults — ⌃Esc and ⌃⌥⇥ — is in play, which is when it is
    /// worth saying what cannot be checked. Said once, under Keyboard, however many there are.
    private var choosesHotKeys: Bool {
        settings.slotHotKeysEnabled
            || (settings.autohide && settings.revealHotKeyEnabled)
            || settings.appsMenuHotKey == .custom
            || (settings.focusHotKeyEnabled && settings.focusHotKey != .focusDefault)
    }

    private var focusNote: String {
        String(
            localized: """
                \(settings.focusHotKey.displayName) moves focus to the bar. The arrow keys move along \
                it, Return opens the item, ⌃Return shows its menu, and Escape goes back to the app \
                you were in. VoiceOver reads each item as you reach it.
                """,
            comment: "Footer under the move-focus shortcut. The argument is the key, e.g. ⌃⌥⇥.")
    }

    /// What is wrong with a role's key, said under it: the key just refused while recording, or
    /// failing that whatever is wrong with the one in place.
    @ViewBuilder
    private func hotKeyWarning(for role: HotKeyRole) -> some View {
        if let problem = refusals[role] ?? hotKeyReview.problem(for: role) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(problem.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private let otherAppsNote = String(
        localized: """
            A shortcut is checked against macOS’s own and DockHarbor’s others. Other apps’ cannot be \
            checked — macOS accepts a shortcut whether or not another app already uses it — so if \
            one does nothing, another app has it.
            """,
        comment: "Footer under a shortcut recorder: what is and is not checked for clashes")

    /// What the chosen Apps Menu key costs, said at the point of choosing it.
    ///
    /// The right-⌘ tap is the only one that can be picked and then quietly not work, because it is
    /// the only one that needs a permission — so the missing permission is reported here rather
    /// than left to be discovered.
    private var appsMenuHotKeyNote: String {
        let shortcut = settings.appsMenuHotKey
        guard shortcut.needsAccessibility, !AXIsProcessTrusted() else { return shortcut.detail }
        let warning = String(
            localized: """
                Accessibility has not been granted, so it will not fire until it is: \
                System Settings ▸ Privacy & Security ▸ Accessibility.
                """,
            comment: "Appended to the shortcut's note when the permission it needs is missing")
        return "\(shortcut.detail) \(warning)"
    }

    private var perDisplayNote: String {
        accessibility == .granted
            ? String(
                localized: """
                    Each display's bar lists only the apps with a window on it. Pinned shortcuts, the \
                    Apps Menu and the Trash stay on every bar, and so does anything with no window open.
                    """,
                comment: "Footer under the display mode picker, with Accessibility granted")
            : String(
                localized: """
                    Needs Accessibility. Until it is granted every display shows the same bar, which is \
                    what All Displays does.
                    """,
                comment: "Footer under the display mode picker, without Accessibility")
    }

    private var slotKeyNote: String {
        let chord = settings.slotChord.modifiers.symbols
        return String(
            localized: """
                \(chord)1 is the first item on the bar and \(chord)0 the tenth, counting past the Apps \
                Menu. Holding \(chord) numbers them. Every choice includes ⌃, so the chord you hold to \
                read the numbers is never also a click gesture.
                """,
            comment: "Footer under the slot hot keys. Each argument is the modifier symbols, e.g. ⌃⌥.")
    }

    private let activityNote = String(
        localized: """
            Sampled only while the keys are down. An app's helper processes count towards it; Safari's \
            tabs cannot, because macOS gives them to launchd rather than to Safari.
            """,
        comment: "Footer under the activity overlay toggle")

    private let previewNote = String(
        localized: """
            Needs Screen Recording. Until it is granted the hover label stays as it is — the window's \
            title, in text.
            """,
        comment: "Footer under the window previews toggle")

    private let sortOrderNote = String(
        localized: """
            Dragging an item on the bar switches back to As Arranged. Separators are hidden while the \
            order is not yours, and come back with it.
            """,
        comment: "Footer under the sort order picker")

    private let fullScreenNote = String(
        localized: """
            macOS reserves no space inside a full-screen space for anything but the menu bar, so the bar \
            can only float over a full-screen window — it cannot push it out of the way. "Reveal on \
            Hover" does there what the menu bar itself does.
            """,
        comment: "Footer under the full-screen behaviour picker")
}

// MARK: - System Dock

