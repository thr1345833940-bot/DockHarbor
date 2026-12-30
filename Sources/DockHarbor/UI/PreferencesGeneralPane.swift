import AppKit
import SwiftUI

// MARK: - General

struct GeneralPane: View {
    @Bindable var store: SettingsStore
    weak var actions: (any PreferencesActions)?
    let updates: UpdateService

    @State private var launchAtLogin = LoginItemService.isEnabled
    @State private var automation = PermissionsService.automationStatus()
    @State private var accessibility = PermissionsService.accessibilityStatus
    @State private var screenRecording = PermissionsService.screenRecordingStatus
    @State private var fullDiskAccess = PermissionsService.fullDiskAccessStatus

    private var settings: Settings { store.settings }

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Launch DockHarbor at login",
                    isOn: Binding(
                        get: { launchAtLogin },
                        set: {
                            launchAtLogin = $0
                            actions?.setLaunchAtLogin($0)
                        }
                    ))
            } footer: {
                FooterText(
                    LoginItemService.requiresApproval ? loginApprovalNote : nil)
            }

            Section {
                Picker(
                    "Updates",
                    selection: Binding(
                        get: { updates.policy },
                        set: { updates.setPolicy($0) }
                    )
                ) {
                    ForEach(UpdatePolicy.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!updates.isAvailable)

                LabeledContent("Version") {
                    HStack(spacing: 8) {
                        Text(verbatim: UpdateService.version()).foregroundStyle(.secondary)
                        // An update a scheduled check held back: the same check brings its alert
                        // forward, so only the label changes.
                        if updates.isAvailable, updates.waitingVersion != nil {
                            Button("Show Update…") { updates.checkForUpdates() }
                        } else if updates.isAvailable {
                            Button("Check Now") { updates.checkForUpdates() }
                                .disabled(!updates.canCheck)
                        }
                    }
                }
            } footer: {
                if updates.isAvailable {
                    FooterText(waitingNote, updates.policy.detail, lastCheckNote)
                } else {
                    FooterText(sourceBuildNote)
                }
            }

            Section("System Dock") {
                Toggle("Hide the system Dock while DockHarbor runs", isOn: $store.settings.suppressSystemDock)
                Button("Restore the System Dock Now") { actions?.restoreSystemDock() }
            }

            Section {
                DisclosureGroup(String(localized: "Advanced Configuration")) {
                    Button("Custom Icons Folder…") { actions?.revealIconOverrides() }
                    Button("Edit Badge Sources…") { actions?.revealBadgeConfiguration() }
                        .disabled(!settings.showBadges)
                    Button("Edit Progress Sources…") { actions?.revealProgressConfiguration() }
                        .disabled(!settings.showProgress)
                }
            } footer: {
                FooterText(iconNote, advancedSourcesNote)
            }

            Section("Permissions") {
                permissionRow(
                    String(localized: "Control Finder"), String(localized: "Needed only to empty the Trash."),
                    automation, PermissionsService.openAutomationSettings)
                permissionRow(
                    String(localized: "Accessibility"),
                    String(
                        localized:
                            "Supports window lists, window clearance, full-screen detection, the right Command shortcut, badges and attention highlights."
                    ),
                    accessibility, { actions?.requestAccessibility() })
                permissionRow(
                    String(localized: "Screen Recording"),
                    String(localized: "Needed only to preview a window on hover."),
                    screenRecording,
                    {
                        // The system prompt appears once and never again; after that only the
                        // settings pane can change the answer, so open it either way.
                        PermissionsService.requestScreenRecording()
                        PermissionsService.openScreenRecordingSettings()
                    })
                permissionRow(
                    String(localized: "Full Disk Access"),
                    String(localized: "Needed only for full recent-document lists and an exact Trash count."),
                    fullDiskAccess, PermissionsService.openFullDiskAccessSettings)
            }

            Section {
                LabeledContent("Configuration Folder") {
                    Button {
                        NSWorkspace.shared.open(Persistence.shared.directory)
                    } label: {
                        Text(Persistence.shared.directory.path).lineLimit(1).truncationMode(.middle)
                    }
                    .help(Persistence.shared.directory.path)
                }
                HStack(spacing: 8) {
                    Button("Export Settings…") { actions?.exportSettings() }
                    Button("Import Settings…") { actions?.importSettings() }
                    Spacer()
                    Button("Restore Defaults…") { actions?.restoreDefaultSettings() }
                }
                HStack(spacing: 8) {
                    Button("Export Layout…") { actions?.exportLayout() }
                    Button("Import Layout…") { actions?.importLayout() }
                    Spacer()
                }
            } header: {
                HStack {
                    Text("Transfer and Reset")
                    FooterText(settingsFileNote).helpOnly()
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshStatuses)
    }

    private func permissionRow(
        _ title: String,
        _ detail: String,
        _ status: PermissionsService.Status,
        _ open: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(status.summary).foregroundStyle(status == .granted ? .secondary : .primary)
                if status != .granted {
                    Button("Grant…") {
                        open()
                        refreshStatuses()
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private let iconNote = String(
        localized: """
            Drop an image named after an app's bundle identifier — com.apple.Safari.png — to replace \
            its icon on the bar; “trash” and “apps-menu” name the other two. The folder opens with a \
            note explaining it, and changes show up straight away. Pinned folders and files are not \
            listed there because a path is not a filename: set those in Finder with Get Info, and the \
            bar draws whatever Finder reports.

            To rename a cell, right-click it and choose Rename.
            """,
        comment: "Footer under the custom icons button")

    private let advancedSourcesNote = String(
        localized: "Custom badge and progress commands are configured in badges.json and progress.json inside the configuration folder.",
        comment: "Footer under Advanced Configuration explaining badge and progress source files")

    private let loginApprovalNote = String(
        localized: "Approve DockHarbor under System Settings ▸ General ▸ Login Items.",
        comment: "Footer shown when macOS requires approval for the login item")

    private var waitingNote: String? {
        updates.waitingVersion.map {
            String(
                localized: "DockHarbor \($0) is available.",
                comment:
                    "Footer under the update settings: a found update is waiting. The argument is its version"
            )
        }
    }

    private var lastCheckNote: String? {
        updates.lastCheck.map {
            let when = $0.formatted(date: .abbreviated, time: .shortened)
            return String(
                localized: "Last checked \(when).",
                comment: "Footer under the update settings. The argument is a date and time")
        }
    }

    private let sourceBuildNote = String(
        localized: """
            This build has no update feed. Check the releases page for new versions.
            """,
        comment: "Footer under the update settings in a development build, which has no update feed")

    private let settingsFileNote = String(
        localized: """
            Export saves your settings as one file, to keep or to take to another Mac, and Import reads \
            one back. Neither importing nor restoring defaults changes the system Dock settings, or anything \
            kept in a file of its own: pinned items, names, icons, and badge and progress sources.

            The layout is what you have pinned, with the names and stack order you gave it. Importing \
            one replaces what is pinned now. Apps are found by what they are rather than where, and \
            folders and files in your home folder by where they sit in it, so a layout from another \
            Mac finds them here; anything that is not here is left out, and you are told what.
            """,
        comment: "Footer under the export, import and restore defaults buttons")

    private func refreshStatuses() {
        launchAtLogin = LoginItemService.isEnabled
        automation = PermissionsService.automationStatus()
        accessibility = PermissionsService.accessibilityStatus
        screenRecording = PermissionsService.screenRecordingStatus
        fullDiskAccess = PermissionsService.fullDiskAccessStatus
    }
}

