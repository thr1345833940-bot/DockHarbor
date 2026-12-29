import AppKit

enum LauncherUninstall {
    /// Only installed bundles outside the system volume and our own bundle are eligible.
    /// Symlinked packages are left to the package manager or Finder.
    static func canTrash(_ url: URL) -> Bool {
        let original = url.standardizedFileURL
        let canonical = original.resolvingSymlinksInPath()
        guard original.pathExtension.lowercased() == "app",
              canonical.pathExtension.lowercased() == "app",
              original.path == canonical.path,
              FileManager.default.fileExists(atPath: original.path),
              Bundle(url: original)?.bundleIdentifier != Bundle.main.bundleIdentifier else { return false }
        let path = canonical.path
        let roots = ["/System", "/usr", "/bin", "/sbin", "/private", "/opt/homebrew", "/Library/Apple"]
        guard !roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return false }
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApps + "/")
    }

    static func bundleSize(_ url: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: url,
            includingPropertiesForKeys: Array(keys), options: []) else { return nil }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }

    @MainActor
    static func availableCleaners() -> [(name: String, url: URL)] {
        let cleaners = [("Pearcleaner", "com.alienator88.Pearcleaner"),
                        ("AppCleaner", "net.freemacsoft.AppCleaner"),
                        ("Uninstally", "com.codenta.uninstally")]
        return cleaners.compactMap { name, id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (name, $0) }
        }
    }
}
