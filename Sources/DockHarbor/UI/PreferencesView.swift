import AppKit
import SwiftUI

@MainActor
protocol PreferencesActions: AnyObject {
    func restoreSystemDock()
    func setLaunchAtLogin(_ enabled: Bool)
    func requestAccessibility()
    func revealBadgeConfiguration()
    func revealProgressConfiguration()
    func revealIconOverrides()
    func setHotKeysSuspended(_ suspended: Bool)
    func exportSettings()
    func importSettings()
    func exportLayout()
    func importLayout()
    func restoreDefaultSettings()
}

/// Copy shared by more than one pane.
enum PreferencesCopy {
    static let lastRoute = String(
        localized: """
            This is the last way left to reach these settings, so it stays on. Turn the other one back \
            on to free it.
            """,
        comment: "Why a toggle that would remove the last route to Settings is locked on")
}

/// Compact contextual help, with full explanatory text available in a popover.
struct FooterText: View {
    private let lines: [String]
    @State private var showingHelp = false
    private var showsSummary = true

    init(_ lines: String?...) { self.lines = lines.compactMap { $0 } }

    func helpOnly() -> Self {
        var copy = self
        copy.showsSummary = false
        return copy
    }

    @ViewBuilder
    var body: some View {
        // A section whose note is conditional passes nothing rather than an empty string; an empty
        // VStack still claims the footer's padding and leaves a gap under the group.
        if !lines.isEmpty {
            HStack {
                if showsSummary {
                    Text(lines[0]).lineLimit(1)
                    Spacer(minLength: 4)
                }
                Button {
                    showingHelp.toggle()
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("More Information"))
                .popover(isPresented: $showingHelp) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(lines, id: \.self) { Text($0) }
                    }
                    .padding()
                    .frame(width: 340, alignment: .leading)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

        }
    }
}


// MARK: - Shared rows

/// The inline "this needs a permission" row, wherever a control depends on one.
struct PermissionPrompt: View {
    let message: String
    let grant: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout)
            Spacer()
            Button("Grant…", action: grant)
        }
    }
}

