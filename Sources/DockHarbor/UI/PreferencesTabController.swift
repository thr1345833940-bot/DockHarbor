import AppKit
import SwiftUI

enum PreferencesPane: CaseIterable, Hashable {
    case appearance, contents, behaviour, displays, launcher, toolbox, general

    var title: String {
        switch self {
        case .appearance: String(localized: "Appearance & Layout")
        case .contents: String(localized: "Bar Contents")
        case .behaviour: String(localized: "Windows & Interaction")
        case .displays: String(localized: "Displays & Full Screen")
        case .launcher: String(localized: "Launcher")
        case .toolbox: String(localized: "Toolbox")
        case .general: String(localized: "General & System")
        }
    }

    var symbol: String {
        switch self {
        case .appearance: "paintbrush"
        case .contents: "square.grid.2x2"
        case .behaviour: "cursorarrow.motionlines"
        case .displays: "display"
        case .launcher: "square.grid.3x3"
        case .toolbox: "wrench.and.screwdriver"
        case .general: "gearshape"
        }
    }
}

@MainActor
struct PreferencesTabController: View {
    let store: SettingsStore
    weak var actions: (any PreferencesActions)?
    let updates: UpdateService
    @ObservedObject var launcher: LauncherPanelController
    var windowProvider: () -> NSWindow? = { nil }
    @State private var selection: PreferencesPane? = .appearance
    @State private var visibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            List(PreferencesPane.allCases.filter { $0 != .toolbox || launcher.toolbox != nil }, id: \.self, selection: $selection) { pane in
                Label(pane.title, systemImage: pane.symbol)
                    .tag(pane)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 190)
        } detail: {
            switch selection ?? .appearance {
            case .appearance: AppearancePane(store: store)
            case .contents: ContentsPane(store: store, actions: actions)
            case .behaviour: BehaviourPane(store: store, actions: actions)
            case .displays: BehaviourPane(store: store, actions: actions, displaysOnly: true)
            case .launcher: LauncherPreferencesPane(launcher: launcher, windowProvider: windowProvider)
            case .toolbox:
                if let toolbox = launcher.toolbox {
                    toolbox.makeSettingsView { id in
                        AnyView(ToolboxShortcutEditor(id: id, toolbox: toolbox, store: store, actions: actions))
                    }
                }
            case .general: GeneralPane(store: store, actions: actions, updates: updates)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: .sidebarToggle)
        .frame(width: 700, height: 560)
    }
}
