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

    func save(_ next: LauncherLayout) throws {
        guard next.isValid else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Persistence.encode(next).write(to: url, options: .atomic)
        layout = next
    }

    static func decode(_ data: Data) throws -> LauncherLayout {
        let decoded = try JSONDecoder().decode(LauncherLayout.self, from: data)
        guard decoded.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return decoded
    }
}
