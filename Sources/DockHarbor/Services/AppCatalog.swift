import AppKit

struct CatalogEntry: Equatable, Sendable {
    /// What choosing the row does.
    ///
    /// The launcher started out as a list of applications and could assume every row was a bundle to
    /// launch. A settings pane is a URL to hand to the workspace, and a power action has no file
    /// behind it at all, so the row has to carry its own verb.
    enum Action: Equatable, Sendable {
        case launch(URL)
        /// Handed to the workspace: a folder to open in Finder, or a settings pane's deep link.
        case open(URL)
        case power(PowerAction)
    }

    var action: Action
    var name: String
    /// Only meaningful for the All Apps list, which is the only one that groups.
    var category: AppCategory = .other
    /// When this app was added to its Applications folder, when available.
    var installedAt: Date?
    var iconModifiedAt: Date?
    var bundleID: String?
    /// Drawn when there is no file to take an icon from.
    var symbolName: String?

    /// The file behind the row, where there is one — for its icon, and for anything that needs a
    /// path. Nil for a power action, which is the point of `Action` being an enum.
    var url: URL? {
        switch action {
        case .launch(let url), .open(let url): url
        case .power: nil
        }
    }

    /// The overwhelmingly common case: an application to launch.
    init(url: URL, name: String, category: AppCategory = .other) {
        self.init(action: .launch(url), name: name, category: category)
    }

    init(action: Action, name: String, category: AppCategory = .other, symbolName: String? = nil) {
        self.action = action
        self.name = name
        self.category = category
        self.symbolName = symbolName
    }
}

/// Finds installed applications for the launcher.
///
/// Deliberately a plain directory scan rather than Launch Services: `LSCopyApplicationURLsForBundleIdentifier`
/// and friends answer "what can open this?", not "what has the user installed?", and the metadata
/// query alternative needs Spotlight to be enabled. Scanning four folders is fast and always works.
enum AppCatalog {
    /// Ordered so that a user's own copy shadows a system one of the same name.
    static var defaultRoots: [URL] {
        var roots: [URL] = []
        if let userApps = FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask).first {
            roots.append(userApps)
        }
        roots.append(URL(fileURLWithPath: "/Applications"))
        roots.append(URL(fileURLWithPath: "/System/Applications"))
        // The user-facing half of CoreServices — Keychain Access, Wireless Diagnostics, About This
        // Mac. The folder *above* it is the system's agent zoo: scanning that turned up 39 bundles
        // here, of which two were apps anyone would launch.
        roots.append(URL(fileURLWithPath: "/System/Library/CoreServices/Applications"))
        return roots
    }

    /// Apps that belong in the list but live nowhere worth scanning.
    static let defaultExtras = [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]

    /// Scans each root plus one level of subdirectories — enough to pick up Utilities — and never
    /// descends into a bundle, which is itself a directory.
    static func scan(
        roots: [URL] = AppCatalog.defaultRoots,
        extras: [URL] = AppCatalog.defaultExtras,
        fileManager: FileManager = .default
    ) -> [CatalogEntry] {
        var seen: Set<String> = []
        var entries: [CatalogEntry] = []

        for url in roots.flatMap({ applications(in: $0, depth: 1, fileManager: fileManager) }) + extras {
            let info = bundleInfo(for: url)
            // Collapse aliases of the same package, retaining separately installed copies.
            let key = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard seen.insert(key).inserted else { continue }
            // Truly faceless background-only daemons (`LSBackgroundOnly`) are not launchable apps.
            // Menu-bar / accessory UI apps (`LSUIElement`, e.g. Splits, Telas, Zones, Snipaste)
            // ARE user-facing apps and must remain discoverable in the launcher and desktop.
            guard !info.isBackgroundOnly else { continue }
            var entry = CatalogEntry(
                url: url,
                name: displayName(for: url, fileManager: fileManager),
                category: info.category ?? fallbackCategory(for: url))
            entry.bundleID = info.bundleID
            let iconDates = [url, url.appendingPathComponent("Contents/Info.plist"),
                             url.appendingPathComponent("Contents/Resources")].compactMap {
                (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }
            entry.iconModifiedAt = iconDates.max()
            if !url.standardizedFileURL.path.hasPrefix("/System/") {
                let dates = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
                entry.installedAt = dates?.addedToDirectoryDate ?? dates?.creationDate
            }
            entries.append(entry)
        }

        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func applications(in root: URL, depth: Int, fileManager: FileManager) -> [URL] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var found: [URL] = []
        for url in contents {
            if url.pathExtension == "app" {
                found.append(url)
            } else if depth > 0, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                found.append(contentsOf: applications(in: url, depth: depth - 1, fileManager: fileManager))
            }
        }
        return found
    }

    private static func displayName(for url: URL, fileManager: FileManager) -> String {
        let name = fileManager.displayName(atPath: url.path)
        // displayName keeps the extension when the Finder would hide it, depending on settings.
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// The Utilities folders are a category in everything but the metadata, and they are where the
    /// system's own tools live — without this, half of "Other" is Disk Utility and its neighbours.
    private static func fallbackCategory(for url: URL) -> AppCategory {
        url.deletingLastPathComponent().lastPathComponent == "Utilities" ? .utilities : .other
    }

    // MARK: - Bundle metadata

    private struct BundleInfo {
        var isBackgroundOnly = false
        var category: AppCategory?
        var bundleID: String?
    }

    /// Reads `Contents/Info.plist` directly rather than through `Bundle`, which would load and cache
    /// a hundred-odd bundles for two keys. An unreadable plist means an ordinary app with no
    /// category — never a reason to drop something from the list.
    private static func bundleInfo(for url: URL) -> BundleInfo {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let keys = plist as? [String: Any]
        else { return BundleInfo() }

        return BundleInfo(
            isBackgroundOnly: flag(keys["LSBackgroundOnly"]),
            category: AppCategory.declared(keys["LSApplicationCategoryType"] as? String),
            bundleID: keys["CFBundleIdentifier"] as? String)
    }

    /// Both agent keys are documented as booleans and written in the wild as `1`, `"1"` and `"true"`.
    private static func flag(_ value: Any?) -> Bool {
        switch value {
        case let number as NSNumber: number.boolValue
        case let string as String: ["1", "true", "yes"].contains(string.lowercased())
        default: false
        }
    }
}

/// Keeps the scan off the main thread and hands back a cached list, so opening the launcher never
/// waits on the file system.
@MainActor
final class AppCatalogService {
    private(set) var entries: [CatalogEntry] = []
    /// Fired when a scan lands, so a launcher that opened mid-scan can fill itself in.
    var onChange: (() -> Void)?
    var onIconsChanged: (() -> Void)?

    private let scan: @Sendable ([URL]) -> [CatalogEntry]

    init(scan: @escaping @Sendable ([URL]) -> [CatalogEntry] = { AppCatalog.scan(roots: $0) }) {
        self.scan = scan
    }

    private var lastScan = Date.distantPast
    private var isScanning = false
    private var scanGeneration: UInt64 = 0
    private var needsScan = false
    private var roots = AppCatalog.defaultRoots
    private let monitor = AppDirectoryMonitor()
    private var started = false
    private var missingSince: [String: Date] = [:]
    private var expiryTask: Task<Void, Never>?

    func configure(extraPaths: [String]) {
        let next = AppCatalog.defaultRoots + extraPaths.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        guard !started || next != roots else { return }
        scanGeneration &+= 1
        roots = next
        started = true
        monitor.start(roots: roots) { [weak self] in self?.invalidate() }
        invalidate()
    }

    func invalidate() {
        lastScan = .distantPast
        if isScanning { needsScan = true }
        else { refreshIfStale(maxAge: 0) }
    }

    /// Drops an explicitly uninstalled application immediately instead of keeping it alive for
    /// the 15-second in-place update grace period.
    func forget(url: URL) {
        scanGeneration &+= 1
        let target = url.standardizedFileURL.path
        missingSince.removeValue(forKey: target)
        let before = entries.count
        entries.removeAll { $0.url?.standardizedFileURL.path == target }
        if entries.count != before {
            onChange?()
        }
        invalidate()
    }

    @discardableResult
    private func applyScan(_ scanned: [CatalogEntry], now: Date = Date()) -> Bool {
        // Preserve the last observed entry during an in-place update. Desktop references live
        // independently of the scan and are never removed merely because a bundle is missing.
        let paths = Set(scanned.compactMap { $0.url?.standardizedFileURL.path })
        var combined = scanned
        for entry in entries {
            guard let path = entry.url?.standardizedFileURL.path, !paths.contains(path) else { continue }
            let since = missingSince[path] ?? now
            missingSince[path] = since
            if now.timeIntervalSince(since) < 15 { combined.append(entry) }
            else { missingSince.removeValue(forKey: path) }
        }
        for path in paths { missingSince.removeValue(forKey: path) }
        let sorted = combined.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let changed = sorted != entries
        if changed {
            let previous = Dictionary(entries.compactMap { entry in entry.url.map { ($0.path, entry) } },
                                      uniquingKeysWith: { first, _ in first })
            if sorted.contains(where: { entry in
                guard let url = entry.url, let old = previous[url.path] else { return false }
                return old.iconModifiedAt != entry.iconModifiedAt
            }) {
                IconService.shared.clear()
                onIconsChanged?()
            }
            entries = sorted
        }
        expiryTask?.cancel()
        if let earliest = missingSince.values.min() {
            let delay = max(0.1, 15 - now.timeIntervalSince(earliest))
            expiryTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.invalidate()
            }
        }
        return changed
    }

    func refreshIfStale(maxAge: TimeInterval = 120) {
        guard !isScanning, Date().timeIntervalSince(lastScan) > maxAge else { return }
        if !started {
            configure(extraPaths: [])
            return
        }
        isScanning = true
        let scanRoots = roots
        let generation = scanGeneration
        let scan = self.scan
        Task {
            let scanned = await Task.detached(priority: .utility) { scan(scanRoots) }.value
            self.isScanning = false
            if generation == self.scanGeneration, scanRoots == self.roots {
                let changed = self.applyScan(scanned)
                self.lastScan = Date()
                if changed {
                    self.preheatCaches(for: self.entries)
                    self.onChange?()
                }
            }
            if self.needsScan {
                self.needsScan = false
                self.invalidate()
            }
        }
    }

    private func preheatCaches(for entries: [CatalogEntry]) {
        LauncherContent.preheatSearchIndex(for: entries)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let iconEntries: [(url: URL, key: String?)] = entries.compactMap { entry in
            guard let url = entry.url else { return nil }
            return (url, entry.bundleID.map { "app:\($0)" })
        }
        IconService.shared.preheat(entries: iconEntries, pointSize: LauncherGridDensity.iconRasterSize, scale: scale)
    }
}
