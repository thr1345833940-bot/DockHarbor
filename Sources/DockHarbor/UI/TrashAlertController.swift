import AppKit

/// Presents a standalone alert after the context menu has closed. Using normal window events
/// keeps the bar and the rest of the desktop usable while the user decides.
@MainActor
final class TrashAlertController: NSObject, NSWindowDelegate {
    private var alert: NSAlert?
    private var completion: ((Int?) -> Void)?

    var isPresented: Bool { alert != nil }

    func present(_ alert: NSAlert, completion: @escaping (Int?) -> Void) {
        guard self.alert == nil else { return }
        self.alert = alert
        self.completion = completion

        alert.layout()
        for (index, button) in alert.buttons.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(buttonPressed(_:))
        }
        let window = alert.window
        window.delegate = self
        window.level = .floating
        if let panel = window as? NSPanel {
            panel.hidesOnDeactivate = false
        }
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        finish(sender.tag)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(nil)
        return false
    }

    private func finish(_ response: Int?) {
        guard let alert else { return }
        let completion = self.completion
        self.alert = nil
        self.completion = nil
        alert.window.delegate = nil
        alert.window.orderOut(nil)
        completion?(response)
    }
}
