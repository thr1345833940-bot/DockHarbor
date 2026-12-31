import AppKit
import SwiftUI

struct ToolboxPanelView: View {
    @ObservedObject var controller: HarborToolboxController
    @State private var followOutput = true

    private static let controlCenterBlue = Color(red: 0.039, green: 0.518, blue: 1.0)

    var body: some View {
        GeometryReader { outer in
            VStack(alignment: .leading, spacing: 12) {
                toolbar
                if !visibleBuiltins.isEmpty { switches(maxHeight: max(56, outer.size.height * 0.34)) }
                else if controller.pinnedIDs.isEmpty && controller.query.isEmpty && !controller.runningOnly {
                    Text("Pin tools in Toolbox settings or search to use them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if controller.filteredTools.isEmpty && controller.selectedTool == nil {
                    emptyCLIState
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GeometryReader { geometry in
                        if geometry.size.width >= 540 {
                            HStack(spacing: 12) {
                                list.frame(width: max(200, geometry.size.width * 0.40 - 6))
                                Rectangle()
                                    .fill(Color.primary.opacity(0.08))
                                    .frame(width: 1)
                                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        } else {
                            VStack(spacing: 8) {
                                list.frame(maxHeight: max(76, geometry.size.height * 0.4))
                                Divider().opacity(0.5)
                                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    }
                }
                if let message = controller.message {
                    HStack {
                        Text(message).font(.caption).lineLimit(2)
                        Spacer()
                        Button { controller.message = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .sheet(item: $controller.editing, onDismiss: { controller.endEditing() }) { tool in
            AddCLIToolSheet(controller: controller, draft: tool)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            scopeTab(title: String(localized: "All"), isSelected: !controller.runningOnly, showDot: false) {
                controller.runningOnly = false
            }
            scopeTab(title: String(localized: "Running"), isSelected: controller.runningOnly, showDot: true) {
                controller.runningOnly = true
            }
            Spacer()
            Button { controller.edit(CLIToolManifest()) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Add CLI")
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func scopeTab(title: String, isSelected: Bool, showDot: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    if showDot {
                        Circle()
                            .fill(Color.green.opacity(isSelected ? 0.95 : 0.65))
                            .frame(width: 5, height: 5)
                    }
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isSelected ? Color.primary.opacity(0.94) : Color.primary.opacity(0.46))
                }
                Capsule()
                    .fill(isSelected ? Color.primary.opacity(0.72) : Color.clear)
                    .frame(height: 1.5)
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var emptyCLIState: some View {
        VStack(spacing: 12) {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "terminal")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.secondary)
                Text("No CLI tools")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button {
                        var tool = CLIToolManifest()
                        tool.lifecycle = .service
                        controller.edit(tool)
                    } label: {
                        Text("New background service")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        controller.edit(CLIToolManifest())
                    } label: {
                        Text("New command")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            Spacer()
        }
    }

    private var visibleBuiltins: [ToolboxToolDefinition] { controller.visibleBuiltins }

    private func switches(maxHeight: CGFloat) -> some View {
        let columns = min(2, max(1, visibleBuiltins.count))
        // Keep space available for CLI output even if the user pins the entire future catalogue.
        let rows = (visibleBuiltins.count + columns - 1) / columns
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) {
                ForEach(visibleBuiltins) { tool in
                    nativeTile(tool)
                        .contextMenu {
                            Button(controller.isPinned(tool.id) ? String(localized: "Remove from toolbox panel")
                                                               : String(localized: "Add to toolbox panel")) {
                                controller.setPinned(tool.id, !controller.isPinned(tool.id))
                            }
                        }
                }
            }
        }
        .frame(height: min(140, maxHeight, CGFloat(rows * 66 + max(0, rows - 1) * 10)))
    }

    @ViewBuilder private func nativeTile(_ tool: ToolboxToolDefinition) -> some View {
        let activity = controller.activity(for: tool.id)
        let status = tool.interaction == .toggle
            ? (activity.isActive ? String(localized: "On") : String(localized: "Off"))
            : (activity.isActive ? String(localized: "Running") : String(localized: "Run"))
        if tool.interaction == .menu, let options = controller.nativeOptions(for: tool) {
            Menu { options } label: {
                HStack(spacing: 11) {
                    ZStack {
                        Circle()
                            .fill(Color.primary.opacity(0.09))
                            .frame(width: 34, height: 34)
                        Image(systemName: tool.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.82))
                    }
                    Text(tool.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 15))
            .overlay(
                RoundedRectangle(cornerRadius: 15)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
            )
        } else {
            tile(title: tool.title, symbol: tool.symbol, status: status, enabled: activity.isActive,
                 action: { controller.invokeNative(tool.id) }, options: controller.nativeOptions(for: tool))
        }
    }

    private func tile(title: String, symbol: String, status: String, enabled: Bool, action: @escaping () -> Void,
                      options: AnyView?) -> some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(alignment: .center, spacing: 11) {
                    ZStack {
                        Circle()
                            .fill(enabled ? Self.controlCenterBlue : Color.primary.opacity(0.09))
                            .frame(width: 34, height: 34)
                        Image(systemName: symbol)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(enabled ? Color.white : Color.primary.opacity(0.80))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary.opacity(enabled ? 0.96 : 0.86))
                            .lineLimit(1)
                        Text(status)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(enabled ? Self.controlCenterBlue : Color.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let options {
                Menu { options } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(
            Color.primary.opacity(enabled ? 0.135 : 0.065),
            in: RoundedRectangle(cornerRadius: 15)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(Color.primary.opacity(enabled ? 0.15 : 0.09), lineWidth: 0.5)
        )
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(controller.filteredTools) { tool in
                    let snapshot = controller.snapshots[tool.id]
                    let isSelected = controller.selectedID == tool.id
                    HStack(spacing: 8) {
                        Button { controller.select(tool.id) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: tool.icon).font(.title3).frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tool.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                    HStack(spacing: 4) {
                                        Circle().fill(color(snapshot?.state ?? .stopped)).frame(width: 6, height: 6)
                                        Text(modeTitle(tool.lifecycle)).lineLimit(1)
                                        Text(stateTitle(snapshot?.state ?? .stopped)).lineLimit(1)
                                    }.font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button {
                            if snapshot?.state.active == true { controller.stop(tool.id) }
                            else {
                                let alreadySelected = controller.selectedID == tool.id
                                if !alreadySelected { controller.select(tool.id) }
                                if alreadySelected || tool.parameters.isEmpty { controller.start(tool) }
                            }
                        } label: {
                            Image(systemName: snapshot?.state.active == true ? "stop.fill" : "play.fill")
                                .foregroundStyle(snapshot?.state.active == true ? Color.secondary : Self.controlCenterBlue)
                        }.buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        isSelected ? Color.primary.opacity(0.12) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? Color.primary.opacity(0.14) : Color.clear, lineWidth: 0.5)
                    )
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let tool = controller.selectedTool {
            let snapshot = controller.snapshots[tool.id]
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.title).font(.headline).lineLimit(1)
                        HStack {
                            Text(stateTitle(snapshot?.state ?? .stopped))
                            if let start = snapshot?.startedAt, snapshot?.state.active == true {
                                Text(Duration.seconds(max(0, Int(Date().timeIntervalSince(start)))).formatted(.time(pattern: .hourMinuteSecond)))
                            }
                            if let code = snapshot?.exitCode { Text("Exit code: \(Int(code))") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        if snapshot?.state.active == true { controller.stop(tool.id) } else { controller.start(tool) }
                    } label: { Image(systemName: snapshot?.state.active == true ? "stop.fill" : "play.fill") }
                    .help(String(localized: "Start or stop"))
                    Button { controller.restart(tool) } label: { Image(systemName: "arrow.clockwise") }
                        .help(String(localized: "Restart"))
                        .disabled(snapshot?.state == .orphaned)
                    Button { controller.edit(tool) } label: { Image(systemName: "pencil") }
                        .help(String(localized: "Edit tool"))
                    Button { controller.remove(tool) } label: { Image(systemName: "trash") }
                        .disabled(snapshot?.state.active == true)
                        .help(String(localized: "Remove tool configuration"))
                }.buttonStyle(.borderless)
                if !tool.parameters.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(tool.parameters) { parameter in parameterControl(parameter) }
                        }
                    }.frame(maxHeight: 110)
                }
                if let message = snapshot?.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Text("Output").font(.caption.weight(.medium))
                    Toggle("Follow output", isOn: $followOutput).toggleStyle(.checkbox).font(.caption)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(sanitizedLog(snapshot?.log ?? ""), forType: .string)
                    }
                    Button("Clear") { controller.clear() }
                }.buttonStyle(.borderless)
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(sanitizedLog(snapshot?.log ?? ""))
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            Color.clear.frame(height: 1).id("log-end")
                        }.padding(8)
                    }
                    .onChange(of: snapshot?.log) { _, _ in
                        if followOutput { reader.scrollTo("log-end", anchor: .bottom) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                if tool.lifecycle == .pty {
                    HStack {
                        TextField("Send command", text: $controller.command).onSubmit { controller.send() }
                        Button("Send") { controller.send() }
                        Button("Ctrl+C") { controller.interrupt() }
                    }.disabled(snapshot?.state.active != true || snapshot?.state == .orphaned)
                }
            }
        } else {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "terminal").font(.system(size: 26, weight: .light)).foregroundStyle(.secondary)
                Text("Select a tool to view its output").font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    @ViewBuilder private func parameterControl(_ parameter: CLIToolManifest.Parameter) -> some View {
        let value = Binding(get: { controller.parameterValues[parameter.id] ?? "" },
                            set: { controller.parameterValues[parameter.id] = $0 })
        switch parameter.kind {
        case .text: TextField(parameter.title, text: value)
        case .select:
            Picker(parameter.title, selection: value) {
                ForEach(parameter.options ?? [], id: \.self) { Text($0).tag($0) }
            }
        case .toggle:
            let enabled = Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = $0 ? "true" : "false" })
            Toggle(parameter.title, isOn: enabled)
        case .path:
            HStack {
                TextField(parameter.title, text: value)
                Button("Choose…") { controller.choosePath(directories: false) { value.wrappedValue = $0 } }
            }
        }
    }
}

func modeTitle(_ mode: CLIToolManifest.Lifecycle) -> String {
    switch mode {
    case .oneshot: String(localized: "Single command")
    case .service: String(localized: "Background service")
    case .pty: String(localized: "Hidden terminal")
    }
}

func stateTitle(_ state: ToolProcessState) -> String {
    switch state {
    case .stopped: String(localized: "Stopped")
    case .starting: String(localized: "Starting")
    case .running: String(localized: "Running")
    case .ready: String(localized: "Ready")
    case .stopping: String(localized: "Stopping")
    case .completed: String(localized: "Completed")
    case .crashed: String(localized: "Crashed")
    case .failed: String(localized: "Failed")
    case .orphaned: String(localized: "Surviving process")
    }
}

func color(_ state: ToolProcessState) -> Color {
    switch state {
    case .running, .ready: .green
    case .starting, .stopping: .orange
    case .failed, .crashed, .orphaned: .red
    default: .secondary
    }
}

/// Display plain text and strip ANSI/OSC control sequences; this view is not a terminal emulator.
func sanitizedLog(_ log: String) -> String {
    let stripped = log.replacingOccurrences(of: "\u{001B}\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)", with: "", options: .regularExpression)
        .replacingOccurrences(of: "\u{001B}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    return String(stripped.unicodeScalars.filter { $0.value >= 32 || $0.value == 10 || $0.value == 9 || $0.value == 13 })
}
