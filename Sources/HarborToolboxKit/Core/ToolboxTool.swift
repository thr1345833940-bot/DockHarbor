import SwiftUI

enum ToolboxCategory: String, CaseIterable, Identifiable {
    case input, desktop, media, productivity
    var id: String { rawValue }
    var title: String {
        switch self {
        case .input: String(localized: "Keyboard, mouse & input")
        case .desktop: String(localized: "Desktop & system")
        case .media: String(localized: "Audio, video & displays")
        case .productivity: String(localized: "Productivity actions")
        }
    }
}

enum ToolboxInteraction {
    case toggle, action, menu
}

enum ToolboxActivity: Equatable {
    case idle, active, busy, attention
    var isActive: Bool { self != .idle }
}

/// Runtime instances exist only while a tool is invoked or has an active operation.
/// A one-shot action normally returns to idle synchronously; an async action stays busy until done.
@MainActor
protocol ToolboxTool: AnyObject {
    var activity: ToolboxActivity { get }
    func invoke(restoring: Bool)
    func shutdown()
    func updateOptions()
    func inputLost()
}

extension ToolboxTool {
    func updateOptions() {}
    func inputLost() { shutdown() }
}

public enum ToolboxTileSize: String, Codable, CaseIterable, Sendable, Identifiable {
    case compact = "1x1"
    case wide = "2x1"
    case large = "2x2"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .compact: "1×1"
        case .wide: "2×1"
        case .large: "2×2"
        }
    }

    public var columns: Int {
        switch self {
        case .compact: 1
        case .wide, .large: 2
        }
    }

    public var rows: Int {
        switch self {
        case .compact, .wide: 1
        case .large: 2
        }
    }
}

@MainActor
struct ToolboxQuickPreset: Identifiable {
    let id: String
    let label: String
    let isSelected: Bool
    let apply: () -> Void
}

/// Lightweight metadata and factories. Listing/searching and rendering an options menu must not
/// create a runtime instance. New tools register a definition and implement their own runtime file.
@MainActor
struct ToolboxToolDefinition: Identifiable {
    let id: String
    let title: String
    var shortTitle: String? = nil
    let symbol: String
    let category: ToolboxCategory
    let interaction: ToolboxInteraction
    var defaultPinned = false
    var defaultTileSize: ToolboxTileSize = .wide
    var allowedTileSizes: [ToolboxTileSize] = [.compact, .wide]
    var keywords: [String] = []
    var allowsShortcut = true
    var suppressesHotKeys = false
    var reportsActivity = true
    var shouldRestore: (ToolboxToolContext) -> Bool = { _ in false }
    var options: (ToolboxToolContext) -> AnyView? = { _ in nil }
    var quickPresets: (ToolboxToolContext) -> [ToolboxQuickPreset] = { _ in [] }
    let make: (ToolboxToolContext) -> any ToolboxTool

    var compactTitle: String { shortTitle ?? title }

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if category.title.localizedCaseInsensitiveCompare(trimmed) == .orderedSame { return true }
        let terms = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        let candidates = [id, title] + (shortTitle.map { [$0] } ?? []) + keywords
        return terms.allSatisfy { term in
            candidates.contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }

    static var registered: [Self] { [KeyboardLockTool.definition, ScrollReverserTool.definition] }
}

/// The narrow interface native tool runtimes and option views receive. Configuration is scoped
/// by ID. The toolbox owns shared inputs, publication and persistence.
@MainActor
struct ToolboxToolContext {
    let read: (String) -> String?
    let write: (String, String) -> Void
    let activity: () -> ToolboxActivity
    let changed: () -> Void
    let updateOptions: () -> Void
    let invoke: () -> Void
    let claimInput: (InputInterceptHub.Options) -> Bool
    let releaseInput: () -> Void
    let isInputAuthorized: () -> Bool
    let requestInputAuthorization: () -> Void
    let report: (String) -> Void

    func bool(_ key: String, default fallback: Bool = false) -> Bool {
        read(key).map { $0 == "true" } ?? fallback
    }
    func integer(_ key: String, default fallback: Int) -> Int {
        read(key).flatMap(Int.init) ?? fallback
    }
    func set(_ key: String, _ value: Bool) { write(key, value ? "true" : "false") }
    func set(_ key: String, _ value: Int) { write(key, String(value)) }
}

/// The only owner of native tool runtime instances. Metadata remains available even for hidden
/// tools without allocating a timer, window, observer or other runtime service.
@MainActor
final class ToolboxNativeCatalog {
    let definitions: [ToolboxToolDefinition]
    private var instances: [String: any ToolboxTool] = [:]
    var context: ((String) -> ToolboxToolContext?)?
    var onChange: (() -> Void)?

    init(definitions: [ToolboxToolDefinition]) {
        precondition(Set(definitions.map(\.id)).count == definitions.count, "Duplicate native tool IDs")
        self.definitions = definitions
    }

    var activeIDs: Set<String> { Set(instances.filter { $0.value.activity.isActive }.keys) }
    var initializedIDs: Set<String> { Set(instances.keys) }
    func activity(for id: String) -> ToolboxActivity { instances[id]?.activity ?? .idle }
    func definition(_ id: String) -> ToolboxToolDefinition? { definitions.first { $0.id == id } }

    func invoke(_ id: String, restoring: Bool = false) {
        guard let definition = definition(id), let context = context?(id) else { return }
        let tool = instances[id] ?? definition.make(context)
        instances[id] = tool
        tool.invoke(restoring: restoring)
        didChange(id)
    }

    func restoreConfiguredTools() {
        for definition in definitions {
            guard let context = context?(definition.id), definition.shouldRestore(context) else { continue }
            invoke(definition.id, restoring: true)
        }
    }

    func updateOptions(_ id: String) {
        instances[id]?.updateOptions()
        didChange(id)
    }

    func inputLost(_ ids: Set<String>) {
        for id in ids {
            instances[id]?.inputLost()
            didChange(id)
        }
    }

    func didChange(_ id: String) {
        if instances[id]?.activity == .idle { instances.removeValue(forKey: id) }
        onChange?()
    }

    func shutdown() {
        let current = Array(instances.values)
        instances.removeAll()
        current.forEach { $0.shutdown() }
        onChange?()
    }

    /// Empty query = curated panel. Search indexes the whole catalogue. Running mode also
    /// exposes hidden active tools so hiding one never takes away the stop control.
    func visible(pinned: Set<String>, order: [String], query: String, runningOnly: Bool) -> [ToolboxToolDefinition] {
        ordered(order).filter { definition in
            let active = activity(for: definition.id).isActive
            if runningOnly && !active { return false }
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return definition.matches(query) }
            return runningOnly || pinned.contains(definition.id)
        }
    }

    func ordered(_ order: [String]) -> [ToolboxToolDefinition] {
        definitions.enumerated().sorted { a, b in
            let i = order.firstIndex(of: a.element.id) ?? Int.max
            let j = order.firstIndex(of: b.element.id) ?? Int.max
            return i == j ? a.offset < b.offset : i < j
        }.map(\.element)
    }
}
