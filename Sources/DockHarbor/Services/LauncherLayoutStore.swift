import Foundation

@MainActor
final class LauncherLayoutStore {
    private let url: URL
    private(set) var layout = LauncherLayout()

    init(directory: URL = SupportDirectory.url) {
        url = directory.appendingPathComponent("launcher-layout.json")
        guard let data = try? Data(contentsOf: url) else { return }
        do {
            let decoded = try Self.decode(data)
            layout = decoded
        } catch {
            let backup = url.appendingPathExtension("invalid-\(UUID().uuidString)")
            try? FileManager.default.moveItem(at: url, to: backup)
            NSLog("DockHarbor: launcher layout could not be loaded: \(error)")
        }
    }

    func save(_ proposed: LauncherLayout, backingUpCurrent: Bool = false) throws {
        var next = proposed
        next.normalizeGridCoordinates()
        guard next.isValid else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoded = try Persistence.encode(next)
        if backingUpCurrent && FileManager.default.fileExists(atPath: url.path) {
            let backup = url.appendingPathExtension("before-import-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: url, to: backup)
        }
        try encoded.write(to: url, options: .atomic)
        layout = next
    }

    static func decode(_ data: Data) throws -> LauncherLayout {
        let decoded = try JSONDecoder().decode(LauncherLayout.self, from: data)
        guard decoded.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return decoded
    }
}
