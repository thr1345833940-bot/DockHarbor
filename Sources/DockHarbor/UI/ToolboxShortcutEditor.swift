import SwiftUI
import HarborToolboxKit

extension ToolboxShortcut {
    var combination: KeyCombination {
        KeyCombination(keyCode: keyCode, modifiers: KeyModifiers(rawValue: modifiers))
    }
    init(_ combination: KeyCombination) {
        self.init(keyCode: combination.keyCode, modifiers: combination.modifiers.rawValue)
    }
}

/// Give existing DockHarbor shortcuts priority and reject collisions from hand-edited tool settings.
struct ToolboxHotKeyPlan {
    var registered: [String: KeyCombination] = [:]
    var rejected: Set<String> = []

    init(bindings: [String: ToolboxShortcut], reserved: Set<KeyCombination>, system: Set<KeyCombination>) {
        let allowedModifiers: KeyModifiers = [.control, .option, .shift, .command]
        let groups = Dictionary(grouping: bindings) { $0.value.combination }
        for (id, shortcut) in bindings {
            let key = shortcut.combination
            guard key.keyCode < 0xFFFF, key.modifiers.isSubset(of: allowedModifiers),
                  key.refusal == nil, !reserved.contains(key), !system.contains(key),
                  groups[key]?.count == 1 else {
                rejected.insert(id)
                continue
            }
            registered[id] = key
        }
    }
}

@MainActor
struct ToolboxShortcutEditor: View {
    let id: String
    @ObservedObject var toolbox: HarborToolboxController
    let store: SettingsStore
    weak var actions: (any PreferencesActions)?
    @State private var refusal: HotKeyProblem?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Keyboard shortcut").foregroundStyle(.secondary)
                Spacer()
                ShortcutRecorder(
                    combination: toolbox.nativeShortcuts[id]?.combination,
                    check: check,
                    onRecord: { toolbox.setNativeShortcut(ToolboxShortcut($0), for: id) },
                    onRefuse: { refusal = $0 },
                    onRecordingChange: { actions?.setHotKeysSuspended($0) }
                ).fixedSize()
                if toolbox.nativeShortcuts[id] != nil {
                    Button("Clear") { toolbox.setNativeShortcut(nil, for: id); refusal = nil }
                        .buttonStyle(.borderless)
                }
            }
            if let problem = refusal ?? (toolbox.unavailableShortcutIDs.contains(id) ? .unavailable : nil) {
                Text(problem.message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func check(_ candidate: KeyCombination) -> HotKeyProblem? {
        if let refusal = candidate.refusal { return refusal }
        for role in HotKeyRole.allCases where store.settings.hotKeys(for: role).contains(candidate) {
            return .ours(role, candidate)
        }
        if toolbox.nativeShortcuts.contains(where: { $0.key != id && $0.value.combination == candidate }) {
            return .toolbox(candidate)
        }
        if SystemShortcuts.enabled().contains(candidate) { return .system(candidate) }
        return nil
    }
}
