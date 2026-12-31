import AppKit
import SwiftUI

struct ToolboxSettingsView: View {
    @ObservedObject var controller: HarborToolboxController
    var shortcutEditor: ((String) -> AnyView)?
    @State private var pathDraft = ""
    @State private var pathBaseline = ""
    @FocusState private var pathFocused: Bool

    var body: some View {
        Form {
            Section("Toolbox panel order") {
                let pinned = controller.builtins.filter { controller.isPinned($0.id) }
                if pinned.isEmpty {
                    Text("Pin tools from the catalogue below.").foregroundStyle(.secondary)
                }
                ForEach(pinned) { tool in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                            .draggable(tool.id)
                        Label(tool.title, systemImage: tool.symbol)
                        Spacer()
                        Button { controller.moveBuiltin(tool.id, by: -1) } label: { Image(systemName: "chevron.up") }
                            .help(String(localized: "Move up"))
                        Button { controller.moveBuiltin(tool.id, by: 1) } label: { Image(systemName: "chevron.down") }
                            .help(String(localized: "Move down"))
                    }
                    .buttonStyle(.borderless)
                    .dropDestination(for: String.self) { ids, _ in
                        guard let source = ids.first, controller.isPinned(source), source != tool.id else { return false }
                        controller.moveBuiltin(source, to: tool.id)
                        return true
                    }
                }
                Text("Hidden tools can still be found by search or used with assigned shortcuts.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Reset toolbox layout") { controller.resetWallLayout() }
            }
            ForEach(ToolboxCategory.allCases) { category in
                let tools = controller.builtins.filter { $0.category == category }
                if !tools.isEmpty {
                    Section(category.title) {
                        ForEach(tools) { tool in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Toggle(tool.title, isOn: Binding(get: { controller.isPinned(tool.id) },
                                                                    set: { controller.setPinned(tool.id, $0) }))
                                    if let options = controller.nativeOptions(for: tool) {
                                        Menu { options } label: { Image(systemName: "ellipsis.circle") }
                                            .menuStyle(.borderlessButton).fixedSize()
                                    }
                                }
                                if tool.allowsShortcut, let shortcutEditor { shortcutEditor(tool.id) }
                            }
                        }
                        if category == .input {
                            Text("Keyboard and scroll tools require input permissions.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Input permission…") { controller.requestPermission() }
                        }
                    }
                }
            }
            Section("CLI environment") {
                TextField("Executable search path", text: $pathDraft)
                    .focused($pathFocused)
                    .onSubmit { commitPath() }
                Button("Sync login shell PATH") {
                    commitPath()
                    pathFocused = false
                    controller.syncPath()
                }.disabled(controller.isSyncing)
                Button("Open tool configuration folder") { controller.openConfigurationFolder() }
            }
            Section("Tool order") {
                Picker("Tool", selection: Binding(get: { controller.selectedID ?? "" },
                                                 set: { controller.select($0) })) {
                    Text("None").tag("")
                    ForEach(controller.tools) { Text($0.title).tag($0.id) }
                }
                HStack {
                    Button("Move up") { controller.moveSelected(by: -1) }
                    Button("Move down") { controller.moveSelected(by: 1) }
                }
            }
            if let message = controller.message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .onAppear { resetPath() }
        .onChange(of: pathFocused) { _, focused in if !focused { commitPath() } }
        .onChange(of: controller.settings.path) { _, _ in
            if !pathFocused || pathDraft == pathBaseline { resetPath() }
        }
        .onDisappear { commitPath() }
    }

    private func resetPath() {
        pathDraft = controller.settings.path
        pathBaseline = pathDraft
    }

    private func commitPath() {
        if pathDraft != pathBaseline { controller.commitPath(pathDraft) }
        resetPath()
    }
}
