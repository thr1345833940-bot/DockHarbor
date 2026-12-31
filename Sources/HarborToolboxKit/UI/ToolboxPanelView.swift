import AppKit
import SwiftUI

struct ToolboxPanelView: View {
    @ObservedObject var controller: HarborToolboxController
    @State private var followOutput = true
    @State private var dropTargetID: String?

    private static let controlCenterBlue = Color(red: 0.039, green: 0.518, blue: 1.0)

    var body: some View {
        ZStack {
            GeometryReader { outer in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        nativeWallSection
                        cliWorkbenchSection(availableHeight: outer.size.height)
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
                    .frame(minHeight: outer.size.height, alignment: .top)
                }
            }

            if controller.isShowingCatalog {
                catalogOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: controller.isShowingCatalog)
        .onChange(of: controller.isDraggingTile) { _, dragging in
            if !dragging { dropTargetID = nil }
        }
        .sheet(item: $controller.editing, onDismiss: { controller.endEditing() }) { tool in
            AddCLIToolSheet(controller: controller, draft: tool)
        }
    }

    // MARK: - Zone 1: Native Bento Tool Wall

    private var nativeWallSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Native tools")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                if controller.isEditingWall {
                    Text("Drag to reorder · Click corner to resize")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Self.controlCenterBlue.opacity(0.9))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    ToolboxIconActionButton(
                        symbol: "plus",
                        help: String(localized: "Add tool")
                    ) {
                        controller.isShowingCatalog = true
                    }
                    ToolboxIconActionButton(
                        symbol: controller.isEditingWall ? "checkmark" : "slider.horizontal.3",
                        help: controller.isEditingWall ? String(localized: "Done") : String(localized: "Edit layout"),
                        isActive: controller.isEditingWall
                    ) {
                        withAnimation(.snappy(duration: 0.2)) {
                            controller.isEditingWall.toggle()
                            if !controller.isEditingWall {
                                dropTargetID = nil
                            }
                        }
                    }
                }
            }

            if !visibleBuiltins.isEmpty {
                ToolboxBentoLayout(rowHeight: 74, spacing: 9) {
                    ForEach(visibleBuiltins) { tool in
                        let size = controller.tileSize(for: tool)
                        bentoTile(tool, size: size)
                            .toolboxTileSize(size)
                    }
                }
                .animation(.snappy(duration: 0.2), value: visibleBuiltins.map(\.id))
                .animation(.snappy(duration: 0.2), value: controller.settings.nativeTileSizes)
            } else {
                Text(emptyNativeMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var emptyNativeMessage: String {
        if !controller.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "No matching native tools")
        }
        if controller.runningOnly {
            return String(localized: "No running native tools")
        }
        return String(localized: "Pin tools in Toolbox settings or search to use them.")
    }

    private var visibleBuiltins: [ToolboxToolDefinition] { controller.visibleBuiltins }

    @ViewBuilder
    private func bentoTile(_ tool: ToolboxToolDefinition, size: ToolboxTileSize) -> some View {
        let activity = controller.activity(for: tool.id)
        let enabled = activity.isActive
        let isEditing = controller.isEditingWall
        let isPinned = controller.isPinned(tool.id)
        let isDropTarget = dropTargetID == tool.id
        let status = tool.interaction == .toggle
            ? (enabled ? String(localized: "On") : String(localized: "Off"))
            : (enabled ? String(localized: "Running") : String(localized: "Run"))
        let options = controller.nativeOptions(for: tool)

        ZStack {
            Group {
                switch size {
                case .compact:
                    compactTileBody(tool: tool, enabled: enabled)
                case .wide:
                    wideTileBody(tool: tool, status: status, enabled: enabled, isPinned: isPinned, options: options, isEditing: isEditing)
                case .large:
                    largeTileBody(tool: tool, status: status, enabled: enabled, isPinned: isPinned, options: options, isEditing: isEditing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 15))
            .onTapGesture {
                guard !isEditing else { return }
                if tool.interaction != .menu {
                    controller.invokeNative(tool.id)
                }
            }

            if !isEditing, size == .compact, let options {
                VStack {
                    HStack {
                        Spacer(minLength: 0)
                        optionsMenuButton(options, compact: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(3)
            }

            if isEditing {
                if isPinned {
                    ToolboxTileDragSurface(id: tool.id, symbol: tool.symbol,
                        onStart: { controller.beginTileDrag(tool.id) },
                        onEnd: { controller.endTileDrag(tool.id) })
                }
                // Top-left remove button
                VStack {
                    HStack {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                controller.setPinned(tool.id, false)
                            }
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.primary)
                                .frame(width: 18, height: 18)
                                .background(.regularMaterial, in: Circle())
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.20), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Remove from toolbox panel"))
                        Spacer()
                    }
                    Spacer()
                }
                .padding(5)

                // Bottom-right size cycle chip
                if tool.allowedTileSizes.count > 1 {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    controller.cycleTileSize(for: tool.id)
                                }
                            } label: {
                                Text(size.label)
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Self.controlCenterBlue.opacity(0.88), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "Switch tile size"))
                        }
                    }
                    .padding(5)
                }
            }
        }
        .background(
            Color.primary.opacity(enabled ? 0.135 : 0.065),
            in: RoundedRectangle(cornerRadius: 15)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(
                    isDropTarget
                        ? Self.controlCenterBlue.opacity(0.85)
                        : Color.primary.opacity(isEditing ? 0.18 : (enabled ? 0.15 : 0.09)),
                    lineWidth: isDropTarget ? 1.5 : (isEditing ? 1 : 0.5)
                )
        )
        .dropDestination(for: String.self) { ids, _ in
            dropTargetID = nil
            guard let source = ids.first else { return false }
            return withAnimation(.snappy(duration: 0.2)) {
                controller.dropTile(source, onto: tool.id)
            }
        } isTargeted: { targeted in
            if isEditing && controller.isDraggingTile {
                dropTargetID = targeted ? tool.id : (dropTargetID == tool.id ? nil : dropTargetID)
            }
        }
        .contextMenu {
            if !isEditing, let options {
                options
                Divider()
            }
            if tool.allowedTileSizes.count > 1 {
                Section(String(localized: "Tile size")) {
                    ForEach(tool.allowedTileSizes) { candidate in
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                controller.setTileSize(candidate, for: tool.id)
                            }
                        } label: {
                            if size == candidate {
                                Label(candidate.label, systemImage: "checkmark")
                            } else {
                                Text(candidate.label)
                            }
                        }
                    }
                }
                Divider()
            }
            Button(controller.isEditingWall ? String(localized: "Done editing layout") : String(localized: "Edit layout")) {
                withAnimation(.snappy(duration: 0.2)) {
                    controller.isEditingWall.toggle()
                }
            }
            Button(isPinned ? String(localized: "Remove from toolbox panel")
                            : String(localized: "Add to toolbox panel")) {
                withAnimation(.snappy(duration: 0.2)) {
                    controller.setPinned(tool.id, !isPinned)
                }
            }
        }
    }

    private func iconBadge(symbol: String, enabled: Bool) -> some View {
        ZStack {
            Circle()
                .fill(enabled ? Self.controlCenterBlue : Color.primary.opacity(0.10))
                .frame(width: 32, height: 32)
            Image(systemName: symbol)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(enabled ? Color.white : Color.primary.opacity(0.82))
        }
    }

    private func compactTileBody(tool: ToolboxToolDefinition, enabled: Bool) -> some View {
        VStack(spacing: 5) {
            iconBadge(symbol: tool.symbol, enabled: enabled)
            Text(tool.compactTitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary.opacity(enabled ? 0.96 : 0.86))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 4)
        }
        .padding(.vertical, 6)
    }

    private func wideTileBody(
        tool: ToolboxToolDefinition,
        status: String,
        enabled: Bool,
        isPinned: Bool,
        options: AnyView?,
        isEditing: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            iconBadge(symbol: tool.symbol, enabled: enabled)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(tool.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(enabled ? 0.96 : 0.88))
                        .lineLimit(1)
                    if !isPinned {
                        Text("Unpinned")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(status)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(enabled ? Self.controlCenterBlue : Color.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !isEditing, let options {
                optionsMenuButton(options)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
    }

    private func largeTileBody(
        tool: ToolboxToolDefinition,
        status: String,
        enabled: Bool,
        isPinned: Bool,
        options: AnyView?,
        isEditing: Bool
    ) -> some View {
        let presets = controller.quickPresets(for: tool)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                iconBadge(symbol: tool.symbol, enabled: enabled)
                Spacer(minLength: 0)
                if !isEditing, let options {
                    optionsMenuButton(options)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(tool.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary.opacity(enabled ? 0.96 : 0.90))
                        .lineLimit(1)
                    if !isPinned {
                        Text("Unpinned")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(status)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(enabled ? Self.controlCenterBlue : Color.secondary)
                    .lineLimit(1)
            }
            if !presets.isEmpty {
                HStack(spacing: 5) {
                    ForEach(presets) { preset in
                        Button {
                            guard !isEditing else { return }
                            preset.apply()
                        } label: {
                            Text(preset.label)
                                .font(.system(size: 10.5, weight: preset.isSelected ? .semibold : .regular))
                                .foregroundStyle(preset.isSelected ? .primary : .secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Color.primary.opacity(preset.isSelected ? 0.16 : 0.06),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isEditing)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
    }

    private func optionsMenuButton(_ options: AnyView, compact: Bool = false) -> some View {
        Menu { options } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: compact ? 18 : 24, height: compact ? 18 : 24)
                .contentShape(Rectangle())
        }
        .help(String(localized: "Options"))
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    // MARK: - Zone 2: Headless CLI Workbench

    private func cliWorkbenchSection(availableHeight: CGFloat) -> some View {
        let minWorkbenchHeight = max(210, availableHeight - 230)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("CLI workbench")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    ToolboxIconActionButton(
                        symbol: "folder",
                        help: String(localized: "Config folder")
                    ) {
                        controller.openConfigurationFolder()
                    }
                    ToolboxIconActionButton(
                        symbol: "plus",
                        help: String(localized: "Add CLI")
                    ) {
                        controller.edit(CLIToolManifest())
                    }
                }
            }

            if controller.filteredTools.isEmpty && controller.selectedTool == nil {
                emptyCLIState
                    .frame(maxWidth: .infinity, minHeight: minWorkbenchHeight)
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
                            list.frame(maxHeight: max(84, geometry.size.height * 0.4))
                            Divider().opacity(0.5)
                            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .frame(minHeight: minWorkbenchHeight)
            }
        }
    }

    private var emptyCLIState: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 8)
            VStack(spacing: 12) {
                Image(systemName: "terminal")
                    .font(.system(size: 24, weight: .light))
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
            .padding(.vertical, 22)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            Spacer(minLength: 8)
        }
    }

    // MARK: - Built-in Tool Catalog Overlay

    private var catalogOverlay: some View {
        ZStack {
            Color.black.opacity(0.32)
                .contentShape(Rectangle())
                .onTapGesture {
                    controller.isShowingCatalog = false
                }

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Manage built-in tools")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Hidden tools can still be found by search or used with assigned shortcuts.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        controller.isShowingCatalog = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(ToolboxCategory.allCases) { category in
                            let tools = controller.builtins.filter { $0.category == category }
                            if !tools.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(category.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    ForEach(tools) { tool in
                                        let pinned = controller.isPinned(tool.id)
                                        let sizes = tool.allowedTileSizes.map(\.label).joined(separator: " / ")
                                        HStack(spacing: 10) {
                                            ZStack {
                                                Circle()
                                                    .fill(Color.primary.opacity(0.09))
                                                    .frame(width: 28, height: 28)
                                                Image(systemName: tool.symbol)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundStyle(.primary.opacity(0.84))
                                            }
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(tool.title)
                                                    .font(.system(size: 12.5, weight: .medium))
                                                    .lineLimit(1)
                                                Text(sizes)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer(minLength: 0)
                                            Button {
                                                withAnimation(.snappy(duration: 0.2)) {
                                                    controller.setPinned(tool.id, !pinned)
                                                }
                                            } label: {
                                                Text(pinned ? String(localized: "Pinned") : String(localized: "+ Pin"))
                                                    .font(.system(size: 11, weight: .medium))
                                                    .foregroundStyle(pinned ? Self.controlCenterBlue : .primary.opacity(0.82))
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 4)
                                                    .background(
                                                        pinned ? Self.controlCenterBlue.opacity(0.16) : Color.primary.opacity(0.08),
                                                        in: RoundedRectangle(cornerRadius: 7)
                                                    )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack {
                    Button(String(localized: "Reset toolbox layout")) {
                        withAnimation(.snappy(duration: 0.2)) {
                            controller.resetWallLayout()
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(String(localized: "Done")) {
                        controller.isShowingCatalog = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(16)
            .frame(maxWidth: 440, maxHeight: 420)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.32), radius: 24, y: 12)
            .padding(20)
        }
    }

    // MARK: - CLI List & Detail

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

/// Compact 26×26pt icon-only section action button with hover capsule and localized tooltip.
private struct ToolboxIconActionButton: View {
    let symbol: String
    let help: String
    var isActive: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    private static let activeBlue = Color(red: 0.039, green: 0.518, blue: 1.0)

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: isActive ? .semibold : .medium))
                .foregroundStyle(
                    isActive
                        ? Self.activeBlue
                        : (isHovered ? Color.primary.opacity(0.92) : Color.secondary)
                )
                .frame(width: 26, height: 26)
                .background(
                    isActive
                        ? Self.activeBlue.opacity(isHovered ? 0.22 : 0.16)
                        : (isHovered ? Color.primary.opacity(0.09) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Display plain text and strip ANSI/OSC control sequences; this view is not a terminal emulator.
func sanitizedLog(_ log: String) -> String {
    let stripped = log.replacingOccurrences(of: "\u{001B}\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)", with: "", options: .regularExpression)
        .replacingOccurrences(of: "\u{001B}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    return String(stripped.unicodeScalars.filter { $0.value >= 32 || $0.value == 10 || $0.value == 9 || $0.value == 13 })
}
