import AppKit
import SwiftUI

// MARK: - Contents

/// What goes on the bar: which cells appear, and what each one is allowed to draw on itself.
struct ContentsPane: View {
    @Bindable var store: SettingsStore
    weak var actions: (any PreferencesActions)?

    @State private var accessibility = PermissionsService.accessibilityStatus
    @State private var fullDiskAccess = PermissionsService.fullDiskAccessStatus

    private var settings: Settings { store.settings }

    var body: some View {
        Form {
            Section {
                Toggle("Show running apps that aren't pinned", isOn: $store.settings.showRunningUnpinned)
                Toggle(
                    "Show menu-bar apps while they have a window",
                    isOn: $store.settings.showAccessoryApps
                )
                .disabled(!settings.showRunningUnpinned)
                .help(
                    settings.showRunningUnpinned
                        ? "A menu-bar app gets a cell only while a window of its own is open."
                        : "Only applies when running apps that aren't pinned are shown.")
                if settings.tracksAccessoryApps, accessibility != .granted {
                    PermissionPrompt(
                        message: String(
                            localized: "Listing their windows needs Accessibility.",
                            comment:
                                "Why showing menu-bar apps with a window needs a permission that isn't granted"
                        )
                    ) {
                        actions?.requestAccessibility()
                        accessibility = PermissionsService.accessibilityStatus
                    }
                }
                Picker("Apps with no open windows", selection: $store.settings.windowlessApps) {
                    ForEach(WindowlessApps.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help("Apps that keep running after their last window closes.")
                if settings.onlyMarkAppsWithWindows, accessibility != .granted {
                    PermissionPrompt(
                        message: String(
                            localized: "Telling which apps have no windows needs Accessibility.",
                            comment:
                                "Why marking only apps with open windows needs a permission that isn't granted"
                        )
                    ) {
                        actions?.requestAccessibility()
                        accessibility = PermissionsService.accessibilityStatus
                    }
                }
                Toggle("Show the Trash", isOn: $store.settings.showTrash)
                Toggle("Show disks and connected servers", isOn: $store.settings.showVolumes)
                    .help(
                        "External disks, disk images and servers, beside the Trash, with Eject in their menu."
                    )
                Toggle(isOn: $store.settings.separatePinGroup) {
                    VStack(alignment: .leading) {
                        Text("Keep pinned apps in their own group")
                        Text("Only applies when items show labels.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!settings.drawsLabels)
                .help(
                    settings.drawsLabels
                        ? "Pinned apps that are not running sit together as compact icons."
                        : "Only applies when items show labels.")
            } header: {
                HStack {
                    Text("Items")
                    FooterText(
                        settings.showAccessoryApps ? accessoryNote : nil,
                        settings.windowlessApps == .unmarked ? unmarkedNote : nil,
                        settings.windowlessApps == .hidden ? windowlessHiddenNote : nil,
                        settings.showVolumes ? volumesNote : nil,
                        pinGroupNote
                    ).helpOnly()
                }
            }

            Section {
                Toggle("Show the Apps Menu", isOn: $store.settings.showAppsMenu)
                    .disabled(!settings.showStatusItem)
                Picker("List", selection: $store.settings.appsMenuSource) {
                    ForEach(AppsMenuSource.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!settings.showAppsMenu)
                Toggle(
                    "Also list System Settings, folders and power actions",
                    isOn: $store.settings.showSystemItems
                )
                .disabled(settings.appsMenuSource != .allApps)
                .help(
                    settings.appsMenuSource == .allApps
                        ? "They sit after the applications and answer the same search."
                        : "Only the All Applications list has room for them.")
                Toggle("Show the menu bar icon", isOn: $store.settings.showStatusItem)
                    .disabled(!settings.showAppsMenu)
            } header: {
                HStack {
                    Text("Apps Menu")
                    FooterText(
                        settings.showStatusItem ? settings.appsMenuSource.detail : PreferencesCopy.lastRoute,
                        settings.showSystemItems && settings.appsMenuSource == .allApps
                            ? systemItemsNote : nil,
                        settings.showAppsMenu ? statusItemNote : PreferencesCopy.lastRoute
                    ).helpOnly()
                }
            }

            Section {
                Toggle("Read the lists macOS keeps for the Dock", isOn: $store.settings.recentDocumentLists)
                if settings.recentDocumentLists, fullDiskAccess != .granted {
                    PermissionPrompt(
                        message: String(
                            localized: "Needs Full Disk Access.",
                            comment:
                                "Why reading the Dock's recent-document lists needs a permission that isn't granted"
                        )
                    ) {
                        PermissionsService.openFullDiskAccessSettings()
                        fullDiskAccess = PermissionsService.fullDiskAccessStatus
                    }
                }
            } header: {
                HStack {
                    Text("Recent Documents")
                    FooterText(recentDocumentsNote).helpOnly()
                }
            }

            Section {
                Toggle("Show a clock at the end of the bar", isOn: $store.settings.showClock)
                if settings.showClock {
                    Picker("Style", selection: $store.settings.clockStyle) {
                        ForEach(ClockStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Shows", selection: $store.settings.clockFormat) {
                        ForEach(ClockFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .disabled(settings.clockStyle != .digital || settings.edge.isVertical)
                    .help(
                        settings.clockStyle != .digital
                            ? "Only a digital clock has a date to show."
                            : "What the clock puts beside the time.")
                }
            } header: {
                HStack {
                    Text("Clock")
                    FooterText(settings.showClock ? clockNote : nil).helpOnly()
                }
            }

            Section {
                Toggle("Show number badges", isOn: $store.settings.showBadges)

            } header: {
                HStack {
                    Text("Badges")
                    FooterText(badgeNote).helpOnly()
                }
            }

            Section {
                Toggle("Show progress bars", isOn: $store.settings.showProgress)
                Toggle("Ask media players where they are", isOn: $store.settings.mediaProgress)
                    .disabled(!settings.showProgress)

            } header: {
                HStack {
                    Text("Progress")
                    FooterText(
                        progressNote,
                        settings.showProgress && settings.mediaProgress ? mediaProgressNote : nil
                    ).helpOnly()
                }
            }

            Section {
                Toggle("Highlight apps that need attention", isOn: $store.settings.highlightAttention)
                if accessibility != .granted {
                    PermissionPrompt(
                        message: String(
                            localized: "Needs Accessibility.",
                            comment:
                                "Why highlighting apps that need attention needs a permission that isn't granted"
                        )
                    ) {
                        actions?.requestAccessibility()
                        accessibility = PermissionsService.accessibilityStatus
                    }
                }
            } header: {
                HStack {
                    Text("Attention")
                    FooterText(attentionNote).helpOnly()
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            accessibility = PermissionsService.accessibilityStatus
            fullDiskAccess = PermissionsService.fullDiskAccessStatus
        }
    }

    private let systemItemsNote = String(
        localized: """
            They sit after the applications and are found by the same search — type “displ” for \
            Displays, “downl” for Downloads, “restart” to restart.
            """,
        comment: "Footer under the system items toggle")

    private let statusItemNote = String(
        localized: """
            Hide it and the bar's Apps Menu becomes the way in: the gear beside its search field opens \
            this window, so you can bring the icon back.
            """,
        comment: "Footer under the Show the menu bar icon toggle")

    private let recentDocumentsNote = String(
        localized: """
            Right-click an app for Open Recent. Without this, DockHarbor reads the app's own File ▸ Open \
            Recent menu, which needs the app running and Accessibility. The Dock's lists have every \
            app, running or not, but macOS keeps them behind Full Disk Access — which lets DockHarbor \
            read any file you can. Nothing else in DockHarbor needs it except an exact count of the Trash.
            """,
        comment: "Footer under the recent documents toggle")

    private var clockNote: String {
        if settings.clockStyle == .analog {
            return String(
                localized: """
                    A dial drawn from the current appearance. Hover it for the month; click it to \
                    open your calendar.
                    """,
                comment: "Footer under the clock controls, analogue style")
        }
        if settings.edge.isVertical {
            return String(
                localized: """
                    A side bar is only one icon wide, so the clock shows the time on two lines and \
                    no date. Hover it for the month; click it to open your calendar.
                    """,
                comment: "Footer under the clock controls, on a left or right bar")
        }
        return String(
            localized: """
                The 12- or 24-hour choice and the order of day and month come from System Settings \
                ▸ Language & Region, so it agrees with the menu bar's clock. Hover it for the month.
                """,
            comment: "Footer under the clock controls, digital style")
    }

    private let accessoryNote = String(
        localized: """
            Menu-bar apps have no Dock cell of their own, so a window one of them opens \
            — its settings, usually — can only be got back to by finding it on screen. This gives \
            such an app a cell for as long as the window is open, and takes it away again when the \
            window closes. DockHarbor's own settings window is included. Only ordinary windows count: \
            menu-bar icons, popovers and panels that float above your work do not, so an app that is \
            merely running stays hidden.
            """,
        comment: "Footer under the menu-bar apps toggle")

    private let volumesNote = String(
        localized: """
            A disk is on the bar for as long as it is mounted. Drop it on the Trash to eject it, as in \
            the Dock, or drop files on it to copy them there. The startup disk and other volumes on the \
            internal drive have nothing to eject and are left off.
            """,
        comment: "Footer under the toggle that shows mounted disks on the bar")

    private let pinGroupNote = String(
        localized: """
            With labels on, a pinned app that is not running is a shortcut rather than a task. Grouped, \
            those shortcuts sit together at the leading end of the bar as compact icons instead of \
            breaking up the run of buttons.
            """,
        comment: "Footer under the pin group toggle")

    private let badgeNote = String(
        localized: """
            DockHarbor reads standard Dock badges automatically when Accessibility is granted, and \
            the Trash badges itself with the number of items it holds. Use badges.json to add \
            custom sources or override a badge.
            """,
        comment: "Footer under the badges toggle")

    private let progressNote = String(
        localized: """
            A cell that has something under way fills up: icons-only bars draw a bar where the running \
            dots go, labelled buttons fill from the left. Files landing in a folder that is on the bar \
            are found on their own and need no permission — they go on the folder's cell, because macOS \
            tells an observer which file is being written but never which app is writing it. Anything \
            else comes from a command you supply in progress.json.
            """,
        comment: "Footer under the progress toggle")

    private let mediaProgressNote = String(
        localized: """
            Music, Spotify and VLC are asked directly, which raises each one's Automation prompt the \
            first time. There is no longer any other way: the private interface the system uses has \
            needed an entitlement since macOS 15.4 and tells an ordinary app nothing. Refuse a prompt \
            and that player simply shows no bar.
            """,
        comment: "Footer under the media progress toggle")

    private let unmarkedNote = String(
        localized: """
            Finder, Mail and other apps that keep running after their last window closes lose \
            their running indicator until they open one again. Hidden running apps move to the \
            Hidden Apps menu at the end of the bar. The app you are using is always marked. \
            Windows on another desktop cannot be seen from this one, so an app whose windows are \
            all elsewhere goes unmarked until you switch to it.
            """,
        comment: "Footer under the choice that leaves apps with no open windows unmarked")

    private let windowlessHiddenNote = String(
        localized: """
            Finder, Mail and other apps that keep running after their last window closes leave the \
            bar until they open one again. A pinned app keeps its place and only loses its running \
            indicator, while hidden running apps move to the Hidden Apps menu at the end of the \
            bar. Windows on another desktop cannot be seen from this one, so an app whose windows \
            are all elsewhere leaves the bar until you switch to it.
            """,
        comment: "Footer under the choice that removes apps with no open windows from the bar")

    private let attentionNote = String(
        localized: """
            A bouncing Dock icon is private to the Dock and cannot be observed. What can: an app putting \
            a dialog or a sheet in front of you while you were working elsewhere. Those cells glow until \
            you visit the app.
            """,
        comment: "Footer under the attention toggle")
}

