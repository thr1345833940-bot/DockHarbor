import SwiftUI
import Foundation

@MainActor
final class ScrollReverserTool: ToolboxTool {
    private let context: ToolboxToolContext
    private var enabled = false
    private var horizontal = false
    init(context: ToolboxToolContext) { self.context = context }

    var activity: ToolboxActivity { enabled ? .active : .idle }

    func invoke(restoring: Bool) {
        if enabled {
            context.set("enabled", false)
            shutdown()
            return
        }
        let horizontal = context.bool("horizontal")
        if context.isInputAuthorized(),
           context.claimInput(.init(reverseVertical: true, reverseHorizontal: horizontal)) {
            enabled = true
            self.horizontal = horizontal
            if !restoring { context.set("enabled", true) }
        } else {
            if !restoring { context.set("enabled", false) }
            context.report(String(localized: "Input interception unavailable"))
        }
        context.changed()
    }

    func updateOptions() {
        guard enabled else { return }
        let requested = context.bool("horizontal")
        if context.claimInput(.init(reverseVertical: true, reverseHorizontal: requested)) {
            horizontal = requested
        } else {
            context.set("horizontal", horizontal)
            context.report(String(localized: "Input interception unavailable"))
        }
        context.changed()
    }

    func shutdown() {
        enabled = false
        context.releaseInput()
        context.changed()
    }

    func inputLost() {
        enabled = false
        context.changed()
    }

    static var definition: ToolboxToolDefinition {
        ToolboxToolDefinition(
            id: "scroll", title: String(localized: "Reverse mouse scrolling"),
            shortTitle: String(localized: "Scroll"), symbol: "computermouse",
            category: .input, interaction: .toggle, defaultPinned: true,
            defaultTileSize: .wide, allowedTileSizes: [.compact, .wide],
            keywords: ["mouse", "scroll", "wheel", "reverse", "鼠标", "滑鼠", "滚轮", "滾輪"],
            reportsActivity: false,
            shouldRestore: { $0.bool("enabled") },
            options: { context in
                let horizontal = Binding(get: { context.bool("horizontal") }, set: {
                    context.set("horizontal", $0)
                    context.updateOptions()
                })
                return AnyView(Group {
                    Toggle("Reverse horizontal scrolling", isOn: horizontal)
                    Button("Input permission…") { context.requestInputAuthorization() }
                })
            },
            make: { ScrollReverserTool(context: $0) })
    }
}
