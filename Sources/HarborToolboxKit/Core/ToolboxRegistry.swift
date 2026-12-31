import Foundation
import Darwin

public struct ToolboxSettings: Codable, Equatable, Sendable {
    public var path = ToolboxRegistry.defaultPath
    public var order: [String] = []
    public var nativeOrder: [String] = []
    /// Nil uses the registry's factory defaults. An empty array means intentionally no tools pinned.
    public var nativePinnedIDs: [String]?
    public var nativeTileSizes: [String: ToolboxTileSize] = [:]
    public var nativeOptions: [String: [String: String]] = [:]
    public var nativeShortcuts: [String: ToolboxShortcut] = [:]
    public init() {}

    enum CodingKeys: String, CodingKey {
        case path, order, nativeOrder, nativePinnedIDs, nativeTileSizes, nativeOptions, nativeShortcuts
        // Read-only migration keys from Phase 1.
        case reverseScroll, reverseHorizontal, lockMinutes, showKeyboard, showScroll
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? path
        order = try c.decodeIfPresent([String].self, forKey: .order) ?? order
        nativeOrder = try c.decodeIfPresent([String].self, forKey: .nativeOrder) ?? nativeOrder
        nativePinnedIDs = try c.decodeIfPresent([String].self, forKey: .nativePinnedIDs)
        nativeTileSizes = try c.decodeIfPresent([String: ToolboxTileSize].self, forKey: .nativeTileSizes) ?? [:]
        nativeOptions = try c.decodeIfPresent([String: [String: String]].self, forKey: .nativeOptions) ?? [:]
        nativeShortcuts = try c.decodeIfPresent([String: ToolboxShortcut].self, forKey: .nativeShortcuts) ?? [:]
        if nativePinnedIDs == nil, c.contains(.showKeyboard) || c.contains(.showScroll) {
            let keyboard = try c.decodeIfPresent(Bool.self, forKey: .showKeyboard) ?? true
            let scroll = try c.decodeIfPresent(Bool.self, forKey: .showScroll) ?? true
            nativePinnedIDs = (keyboard ? ["keyboard"] : []) + (scroll ? ["scroll"] : [])
        }
        if let enabled = try c.decodeIfPresent(Bool.self, forKey: .reverseScroll),
           nativeOptions["scroll"]?["enabled"] == nil {
            nativeOptions["scroll", default: [:]]["enabled"] = String(enabled)
        }
        if let horizontal = try c.decodeIfPresent(Bool.self, forKey: .reverseHorizontal),
           nativeOptions["scroll"]?["horizontal"] == nil {
            nativeOptions["scroll", default: [:]]["horizontal"] = String(horizontal)
        }
        if let minutes = try c.decodeIfPresent(Int.self, forKey: .lockMinutes),
           nativeOptions["keyboard"]?["minutes"] == nil {
            nativeOptions["keyboard", default: [:]]["minutes"] = String(minutes)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(order, forKey: .order)
        try c.encode(nativeOrder, forKey: .nativeOrder)
        try c.encodeIfPresent(nativePinnedIDs, forKey: .nativePinnedIDs)
        try c.encode(nativeTileSizes, forKey: .nativeTileSizes)
        try c.encode(nativeOptions, forKey: .nativeOptions)
        try c.encode(nativeShortcuts, forKey: .nativeShortcuts)
    }
}

@MainActor
final class ToolboxRegistry {
    nonisolated static var defaultPath: String {
        ["/opt/homebrew/bin", "/usr/local/bin", FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin").path, "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
    }
    let directory: URL
    private let settingsURL: URL
    private var watcher: DispatchSourceFileSystemObject?
    private var fileWatchers: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?

    init(root: URL) {
        directory = root.appendingPathComponent("tools", isDirectory: true)
        settingsURL = root.appendingPathComponent("toolbox-settings.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                  attributes: [.posixPermissions: 0o700])
    }

    func start() {
        guard watcher == nil else { return }
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleReload() }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
        attachFiles()
    }

    private func files() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                       options: [.skipsHiddenFiles]))?.filter { $0.pathExtension == "json" } ?? []
    }

    private func attachFiles() {
        fileWatchers.forEach { $0.cancel() }
        fileWatchers = files().compactMap { url in
            let fd = open(url.path, O_EVTONLY | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .main)
            source.setEventHandler { [weak self] in self?.scheduleReload() }
            source.setCancelHandler { close(fd) }
            source.resume()
            return source
        }
    }

    private func scheduleReload() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.attachFiles()
                self?.onChange?()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    func load(previous: [CLIToolManifest] = []) -> [CLIToolManifest] {
        var result: [CLIToolManifest] = []
        for url in files() {
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      (values.fileSize ?? Int.max) <= 256 * 1024 else { throw ToolboxError.invalidManifest }
                let manifest = try JSONDecoder().decode(CLIToolManifest.self, from: Data(contentsOf: url))
                guard manifest.id != "__dockharbor_path_sync", manifest.id == url.deletingPathExtension().lastPathComponent else { throw ToolboxError.invalidManifest }
                result.append(manifest)
            } catch {
                if let old = previous.first(where: { $0.id == url.deletingPathExtension().lastPathComponent }) {
                    result.append(old)
                }
                onError?("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func save(_ tool: CLIToolManifest) throws {
        try tool.validate()
        guard tool.id != "__dockharbor_path_sync" else { throw ToolboxError.invalidManifest }
        let file = directory.appendingPathComponent(tool.id + ".json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(tool).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func remove(_ id: String) throws {
        guard CLIToolManifest.validID(id) else { throw ToolboxError.invalidManifest }
        try FileManager.default.removeItem(at: directory.appendingPathComponent(id + ".json"))
    }

    func loadSettings() -> ToolboxSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(ToolboxSettings.self, from: data) else { return ToolboxSettings() }
        return settings
    }

    func saveSettings(_ settings: ToolboxSettings) throws {
        try JSONEncoder().encode(settings).write(to: settingsURL, options: .atomic)
    }

    func stop() {
        pending?.cancel()
        watcher?.cancel()
        watcher = nil
        fileWatchers.forEach { $0.cancel() }
        fileWatchers.removeAll()
    }
}
