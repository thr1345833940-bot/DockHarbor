import SwiftUI
import AppKit
import Carbon

@MainActor
final class KeyboardLockTool: NSObject, ToolboxTool {
    private let context: ToolboxToolContext

    init(context: ToolboxToolContext) {
        self.context = context
        super.init()
    }

    var activity: ToolboxActivity { locked ? .attention : .idle }
    private var windows: [NSPanel] = []
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?
    private(set) var locked = false
    private(set) var deadline: TimeInterval?

    func canLock() -> Bool { !IsSecureEventInputEnabled() && !NSScreen.screens.isEmpty }

    func start(minutes: Int) {
        guard [2, 5, 15].contains(minutes) else { return }
        stop()
        locked = true
        deadline = ProcessInfo.processInfo.systemUptime + Double(minutes * 60)
        for screen in NSScreen.screens {
            let frame = NSRect(x: screen.visibleFrame.midX - 150, y: screen.visibleFrame.maxY - 48, width: 300, height: 40)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
            effect.material = .hudWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 10
            effect.layer?.masksToBounds = true
            let button = NSButton(title: String(localized: "Keyboard locked — click to unlock"),
                                  target: self, action: #selector(unlock))
            button.isBordered = false
            button.frame = effect.bounds
            button.autoresizingMask = [.width, .height]
            effect.addSubview(button)
            panel.contentView = effect
            panel.orderFrontRegardless()
            windows.append(panel)
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.unlock() }
            })
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.unlock() }
        }
        // Also release when secure input becomes active.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let deadline = self.deadline else { return }
                if ProcessInfo.processInfo.systemUptime >= deadline || IsSecureEventInputEnabled()
                    || self.windows.count != NSScreen.screens.count { self.unlock() }
            }
        }
    }

    @objc private func unlock() { shutdown() }

    func stop() {
        locked = false
        deadline = nil
        timer?.invalidate(); timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }
}

extension KeyboardLockTool {
    func invoke(restoring: Bool) {
        guard !locked else { shutdown(); return }
        guard !restoring, context.isInputAuthorized(), canLock() else {
            context.report(String(localized: "Input interception unavailable"))
            return
        }
        let minutes = context.integer("minutes", default: 5)
        start(minutes: [2, 5, 15].contains(minutes) ? minutes : 5)
        if !context.claimInput(.init(keyboardUntil: deadline)) {
            stop()
            context.report(String(localized: "Input interception unavailable"))
        }
        context.changed()
    }

    func shutdown() {
        stop()
        context.releaseInput()
        context.changed()
    }

    func inputLost() {
        stop()
        context.changed()
    }

    static var definition: ToolboxToolDefinition {
        ToolboxToolDefinition(
            id: "keyboard", title: String(localized: "Keyboard cleaning lock"),
            shortTitle: String(localized: "Key Lock"), symbol: "keyboard",
            category: .input, interaction: .toggle, defaultPinned: true,
            defaultTileSize: .wide, allowedTileSizes: [.compact, .wide, .large],
            keywords: ["keyboard", "clean", "lock", "键盘", "鍵盤", "清洁", "清潔", "suo"],
            suppressesHotKeys: true,
            options: { context in
                AnyView(Group {
                    Section("Automatic unlock") {
                        ForEach([2, 5, 15], id: \.self) { minutes in
                            Button {
                                context.set("minutes", minutes)
                            } label: {
                                if context.integer("minutes", default: 5) == minutes {
                                    Label { Text("\(minutes) min") } icon: { Image(systemName: "checkmark") }
                                } else { Text("\(minutes) min") }
                            }
                            .disabled(context.activity().isActive)
                        }
                    }
                    Button("Input permission…") { context.requestInputAuthorization() }
                })
            },
            quickPresets: { context in
                let selected = context.integer("minutes", default: 5)
                let locked = context.activity().isActive
                return [2, 5, 15].map { minutes in
                    ToolboxQuickPreset(
                        id: "minutes-\(minutes)",
                        label: String(localized: "\(minutes) min"),
                        isSelected: selected == minutes,
                        apply: {
                            guard !locked else { return }
                            context.set("minutes", minutes)
                        }
                    )
                }
            },
            make: { KeyboardLockTool(context: $0) })
    }
}
