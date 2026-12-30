import ApplicationServices
import Foundation

/// Host-supplied paths and permission boundary. No DockHarbor types cross into the library.
@MainActor
public struct ToolboxHostContext {
    public let root: URL
    public let runtimeDirectory: URL
    let isInputAuthorized: () -> Bool
    let requestInputAuthorization: () -> Void

    public init(
        root: URL,
        runtimeDirectory: URL? = nil,
        isInputAuthorized: @escaping () -> Bool = { AXIsProcessTrusted() },
        requestInputAuthorization: @escaping () -> Void = {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        }
    ) {
        self.root = root
        self.runtimeDirectory = runtimeDirectory ?? root.appendingPathComponent("toolbox-runtime", isDirectory: true)
        self.isInputAuthorized = isInputAuthorized
        self.requestInputAuthorization = requestInputAuthorization
    }
}

/// Platform-neutral representation of the Carbon/AppKit shortcut used by the host registrar.
public struct ToolboxShortcut: Codable, Equatable, Hashable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32
    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}
