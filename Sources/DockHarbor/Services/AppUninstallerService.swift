import AppKit
import Foundation
import TrashKit

/// Category of an item discovered during an application uninstall scan.
enum UninstallItemKind: String, CaseIterable, Sendable {
    case application
    case applicationSupport
    case preferences
    case caches
    case containers
    case groupContainers
    case savedState
    case webKit
    case httpStorages
    case logs
    case cookies
    case launchAgents
    case applicationScripts
    case crashReports

    var title: String {
        switch self {
        case .application:
            String(localized: "Application", comment: "Uninstall category: the .app bundle itself")
        case .applicationSupport:
            String(localized: "Application Support", comment: "Uninstall category: ~/Library/Application Support")
        case .preferences:
            String(localized: "Preferences", comment: "Uninstall category: ~/Library/Preferences")
        case .caches:
            String(localized: "Caches", comment: "Uninstall category: ~/Library/Caches")
        case .containers:
            String(localized: "Containers", comment: "Uninstall category: ~/Library/Containers")
        case .groupContainers:
            String(localized: "Shared Containers", comment: "Uninstall category: ~/Library/Group Containers")
        case .savedState:
            String(localized: "Saved State", comment: "Uninstall category: ~/Library/Saved Application State")
        case .webKit:
            String(localized: "WebKit Data", comment: "Uninstall category: ~/Library/WebKit")
        case .httpStorages:
            String(localized: "HTTP Storages", comment: "Uninstall category: ~/Library/HTTPStorages")
        case .logs:
            String(localized: "Logs", comment: "Uninstall category: ~/Library/Logs")
        case .cookies:
            String(localized: "Cookies", comment: "Uninstall category: ~/Library/Cookies")
        case .launchAgents:
            String(localized: "Launch Agents", comment: "Uninstall category: ~/Library/LaunchAgents")
        case .applicationScripts:
            String(localized: "Application Scripts", comment: "Uninstall category: ~/Library/Application Scripts")
        case .crashReports:
            String(localized: "Crash Reports", comment: "Uninstall category: ~/Library/Logs/DiagnosticReports")
        }
    }

    var sortOrder: Int {
        switch self {
        case .application: 0
        case .applicationSupport: 1
        case .containers: 2
        case .groupContainers: 3
        case .preferences: 4
        case .caches: 5
        case .launchAgents: 6
        case .applicationScripts: 7
        case .savedState: 8
        case .httpStorages: 9
        case .webKit: 10
        case .cookies: 11
        case .logs: 12
        case .crashReports: 13
        }
    }

    /// Group containers may be shared by multiple apps from the same developer, so they are
    /// presented unchecked by default for safety.
    var selectedByDefault: Bool {
        self != .groupContainers
    }
}

/// One file or directory associated with an application to be moved to the Trash.
struct UninstallItem: Identifiable, Equatable, Sendable {
    var id: String { url.standardizedFileURL.path }
    let url: URL
    let kind: UninstallItemKind
    let sizeBytes: Int64
    var isSelected: Bool
    var requiresReview = false

    var displayName: String {
        url.lastPathComponent
    }

    func displayPath(homeDirectory: URL) -> String {
        let path = url.standardizedFileURL.path
        let home = homeDirectory.standardizedFileURL.path
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

/// Bundle identity and embedded helper identifiers gathered from an `.app` package.
struct UninstallTarget: Sendable {
    let appURL: URL
    let appName: String
    let bundleID: String?
    let version: String?
    let subBundleIDs: Set<String>
    let allBundleIDs: Set<String>
}

/// Outcome of moving selected uninstall items to the Trash.
struct UninstallResult: Sendable {
    let removedApplication: Bool
    let removedURLs: [URL]
    let failures: [(url: URL, reason: String)]
    var wasCancelled: Bool = false
}

/// Pure, testable leftover scanner and Trash-based uninstaller for macOS applications.
///
/// Follows the safety conventions of professional uninstallers (AppCleaner / Pearcleaner):
/// - Matches strictly by exact/scoped bundle identifiers (including embedded PlugIns, LoginItems,
///   and XPCServices), and only allows exact directory/file name matching for distinctive names.
/// - Refuses `com.apple.*` matches for non-Apple targets and never touches DockHarbor itself.
/// - Marks `Group Containers` unchecked by default because they can be shared across a suite.
/// - Never permanently deletes anything: every removal goes through `Trash.moveToTrash`.
enum AppUninstallerService {
    /// Common words that must never trigger bare name-based matching in `~/Library`.
    private static let genericNames: Set<String> = [
        "agent", "app", "application", "books", "calendar", "client", "cloud",
        "daemon", "drive", "editor", "files", "finder", "helper", "home",
        "launcher", "login", "mail", "maps", "music", "news", "notes",
        "photos", "player", "preview", "server", "service", "settings",
        "studio", "sync", "system", "terminal", "tool", "tools", "tv",
        "update", "updater", "viewer",
    ]

    /// Inspects an `.app` bundle and extracts its identifier plus embedded helper bundle IDs.
    static func inspect(appURL: URL, fallbackName: String? = nil) -> UninstallTarget {
        let info = readInfoPlist(at: appURL)
        let bundleID = info.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBundleID = (bundleID?.isEmpty == false) ? bundleID : nil
        let rawName = fallbackName ?? appURL.deletingPathExtension().lastPathComponent
        let cleanName = rawName.hasSuffix(".app") ? String(rawName.dropLast(4)) : rawName

        var subIDs: Set<String> = []
        let subDirs = [
            "Contents/PlugIns",
            "Contents/Library/LoginItems",
            "Contents/XPCServices",
            "Contents/Helpers",
        ]
        let fm = FileManager.default
        for rel in subDirs {
            let dir = appURL.appendingPathComponent(rel)
            guard let children = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                let ext = child.pathExtension.lowercased()
                guard ext == "app" || ext == "appex" || ext == "xpc" else { continue }
                if let subID = readInfoPlist(at: child).bundleID?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !subID.isEmpty,
                   !subID.lowercased().hasPrefix("com.apple.") {
                    subIDs.insert(subID)
                }
            }
        }

        var allIDs = subIDs
        if let cleanBundleID { allIDs.insert(cleanBundleID) }

        return UninstallTarget(
            appURL: appURL.standardizedFileURL,
            appName: cleanName,
            bundleID: cleanBundleID,
            version: info.version,
            subBundleIDs: subIDs,
            allBundleIDs: allIDs)
    }

    /// Scans `homeDirectory/Library` for files and directories associated with `target`.
    /// Passing a custom `homeDirectory` allows deterministic unit tests without touching real data.
    static func scan(
        target: UninstallTarget,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        includeApplication: Bool = true,
        otherApplications: [CatalogEntry] = []
    ) -> [UninstallItem] {
        let fm = FileManager.default
        var results: [UninstallItem] = []
        var seenCanonical: Set<String> = []
        let targetPath = target.appURL.resolvingSymlinksInPath().standardizedFileURL.path
        let others = otherApplications.filter {
            $0.url?.resolvingSymlinksInPath().standardizedFileURL.path != targetPath
        }
        let protectedIDs = Set(others.compactMap(\.bundleID).map { $0.lowercased() })
        let sharedPrimaryID = target.bundleID.map { protectedIDs.contains($0.lowercased()) } ?? false
        let protectedNames = Set(others.flatMap { entry in
            [entry.name, entry.url?.deletingPathExtension().lastPathComponent ?? ""]
        }.map { $0.lowercased().filter { !$0.isWhitespace } })
        let ownIDs = Set(target.allBundleIDs.map { $0.lowercased() })

        func appendIfNew(_ url: URL, kind: UninstallItemKind, within allowedRoot: URL? = nil) {
            let standardized = url.standardizedFileURL
            var requiresReview = false
            if kind != .application {
                // Strip known suffixes only; a sibling product's longer identifier wins.
                let name = stripTrailingExtensions(standardized.lastPathComponent,
                    extensions: ["plist", "binarycookies", "log", "savedState"]).lowercased()
                let ownMatch = mostSpecificID(name, ids: ownIDs)
                let otherMatch = mostSpecificID(name, ids: protectedIDs)
                if let otherMatch, otherMatch.count >= (ownMatch?.count ?? 0) { return }
                let compactName = name.filter { !$0.isWhitespace }
                if protectedNames.contains(compactName), ownMatch != name { return }
                if kind == .crashReports, protectedNames.contains(where: { other in
                    !other.isEmpty && ["_", "-", "."].contains { compactName.hasPrefix(other + $0) }
                }) { return }
                if kind == .groupContainers,
                   matchesGroupContainer(name: name, bundleIDs: protectedIDs) { return }
                let byHostExact = allowedRoot?.lastPathComponent == "ByHost" && ownIDs.contains { id in
                    guard name.hasPrefix(id + ".") else { return false }
                    return UUID(uuidString: String(name.dropFirst(id.count + 1))) != nil
                }
                requiresReview = kind == .groupContainers || !(ownIDs.contains(name) || byHostExact)
                // Other installed copies with the same bundle ID may still need these files.
                if sharedPrimaryID { return }
            }
            guard fm.fileExists(atPath: standardized.path) else { return }

            if let allowedRoot {
                // Guard against symlinks escaping the scanned Library directory.
                let rootPath = allowedRoot.resolvingSymlinksInPath().standardizedFileURL.path
                let candidatePath = standardized.resolvingSymlinksInPath().standardizedFileURL.path
                let libraryPath = homeDirectory.appendingPathComponent("Library")
                    .resolvingSymlinksInPath().standardizedFileURL.path
                guard rootPath.hasPrefix(libraryPath + "/"),
                      candidatePath.hasPrefix(rootPath + "/") else { return }
            }

            let canonicalKey = standardized.path.lowercased()
            guard seenCanonical.insert(canonicalKey).inserted else { return }

            let size = itemSize(standardized)
            results.append(UninstallItem(
                url: standardized,
                kind: kind,
                sizeBytes: size,
                isSelected: kind.selectedByDefault && !requiresReview,
                requiresReview: requiresReview))
        }

        if includeApplication {
            appendIfNew(target.appURL, kind: .application)
        }

        // Never sweep Apple system leftovers for third-party or missing bundle IDs.
        let ownID = Bundle.main.bundleIdentifier?.lowercased()
        let allowedIDs = target.allBundleIDs.filter { raw in
            let id = raw.lowercased()
            if let ownID, id == ownID { return false }
            if id.hasPrefix("com.apple.") && target.bundleID?.lowercased().hasPrefix("com.apple.") != true {
                return false
            }
            return true
        }
        let allowNameMatch = isSafeNameForMatching(target.appName)
        let library = homeDirectory.appendingPathComponent("Library", isDirectory: true)

        // 1. Directory-level matches (bundle ID exact/scoped, or distinctive exact app name).
        let nameEnabledDirs: [(String, UninstallItemKind)] = [
            ("Application Support", .applicationSupport),
            ("Caches", .caches),
            ("Logs", .logs),
            ("WebKit", .webKit),
            ("HTTPStorages", .httpStorages),
        ]
        for (relative, kind) in nameEnabledDirs {
            let dir = library.appendingPathComponent(relative, isDirectory: true)
            for child in listChildren(of: dir) {
                let name = child.lastPathComponent
                if matchesEntry(
                    name: name,
                    bundleIDs: allowedIDs,
                    appName: target.appName,
                    allowNameMatch: allowNameMatch,
                    stripExtensions: ["plist", "binarycookies", "log"]) {
                    appendIfNew(child, kind: kind, within: dir)
                }
            }
        }

        // 2. Strictly bundle-ID-scoped directories (never bare app name).
        let idOnlyDirs: [(String, UninstallItemKind)] = [
            ("Containers", .containers),
            ("Application Scripts", .applicationScripts),
            ("Saved Application State", .savedState),
        ]
        for (relative, kind) in idOnlyDirs {
            let dir = library.appendingPathComponent(relative, isDirectory: true)
            for child in listChildren(of: dir) {
                if matchesBundleIDOnly(name: child.lastPathComponent, bundleIDs: allowedIDs, stripExtensions: ["savedState"]) {
                    appendIfNew(child, kind: kind, within: dir)
                }
            }
        }

        // 3. Shared Group Containers — matched conservatively and unchecked by default.
        let groupDir = library.appendingPathComponent("Group Containers", isDirectory: true)
        for child in listChildren(of: groupDir) {
            if matchesGroupContainer(name: child.lastPathComponent, bundleIDs: allowedIDs) {
                appendIfNew(child, kind: .groupContainers, within: groupDir)
            }
        }

        // 4. Preferences & Preferences/ByHost.
        let prefsDir = library.appendingPathComponent("Preferences", isDirectory: true)
        for child in listChildren(of: prefsDir) {
            if matchesBundleIDOnly(name: child.lastPathComponent, bundleIDs: allowedIDs, stripExtensions: ["plist"]) {
                appendIfNew(child, kind: .preferences, within: prefsDir)
            }
        }
        let byHostDir = prefsDir.appendingPathComponent("ByHost", isDirectory: true)
        for child in listChildren(of: byHostDir) {
            if matchesBundleIDOnly(name: child.lastPathComponent, bundleIDs: allowedIDs, stripExtensions: ["plist"]) {
                appendIfNew(child, kind: .preferences, within: byHostDir)
            }
        }

        // 5. Cookies.
        let cookiesDir = library.appendingPathComponent("Cookies", isDirectory: true)
        for child in listChildren(of: cookiesDir) {
            if matchesBundleIDOnly(name: child.lastPathComponent, bundleIDs: allowedIDs, stripExtensions: ["binarycookies"]) {
                appendIfNew(child, kind: .cookies, within: cookiesDir)
            }
        }

        // 6. User LaunchAgents.
        let launchAgentsDir = library.appendingPathComponent("LaunchAgents", isDirectory: true)
        for child in listChildren(of: launchAgentsDir) {
            if matchesBundleIDOnly(name: child.lastPathComponent, bundleIDs: allowedIDs, stripExtensions: ["plist"]) {
                appendIfNew(child, kind: .launchAgents, within: launchAgentsDir)
            }
        }

        // 7. Diagnostic / Crash Reports (matches distinctive app name prefix with separator).
        if allowNameMatch {
            let reportsDir = library.appendingPathComponent("Logs/DiagnosticReports", isDirectory: true)
            let foldedApp = target.appName.lowercased()
            for child in listChildren(of: reportsDir) {
                let name = child.lastPathComponent.lowercased()
                let isCrashFile = name.hasSuffix(".ips") || name.hasSuffix(".crash") || name.hasSuffix(".diag")
                guard isCrashFile else { continue }
                if name.hasPrefix(foldedApp + "_") || name.hasPrefix(foldedApp + "-") || name.hasPrefix(foldedApp + ".") {
                    appendIfNew(child, kind: .crashReports, within: reportsDir)
                }
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.kind.sortOrder != rhs.kind.sortOrder {
                return lhs.kind.sortOrder < rhs.kind.sortOrder
            }
            if lhs.sizeBytes != rhs.sizeBytes {
                return lhs.sizeBytes > rhs.sizeBytes
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    /// Moves selected items to the Trash (preserving Finder "Put Back"), with automatic fallback to
    /// `NSWorkspace.recycle` and Finder AppleEvent deletion for `root:wheel` / Mac App Store apps.
    ///
    /// When the `.app` bundle itself is selected, it is trashed **first**; if moving the app fails
    /// or the user cancels Finder's authentication prompt, `~/Library` leftovers are left intact so
    /// an installed app never loses its data mid-cancel.
    typealias TrashBatchHandler = @Sendable ([URL]) async -> (
        removed: [URL], failures: [(url: URL, reason: String)], cancelled: Bool
    )

    static func moveSelectedToTrash(
        items: [UninstallItem],
        appURL: URL,
        trashBatch: TrashBatchHandler = AppUninstallerService.trashBatchWithFallback
    ) async -> UninstallResult {
        let selected = items.filter(\.isSelected)
        let targetAppPath = appURL.standardizedFileURL.path
        let appItems = selected.filter { $0.url.standardizedFileURL.path == targetAppPath }
        let leftoverItems = selected.filter { $0.url.standardizedFileURL.path != targetAppPath }

        var allRemoved: [URL] = []
        var allFailures: [(url: URL, reason: String)] = []

        if !appItems.isEmpty {
            let outcome = await trashBatch(appItems.map(\.url))
            allRemoved.append(contentsOf: outcome.removed)
            if outcome.cancelled {
                return UninstallResult(
                    removedApplication: false,
                    removedURLs: allRemoved,
                    failures: [],
                    wasCancelled: true)
            }
            if !outcome.failures.isEmpty {
                allFailures.append(contentsOf: outcome.failures)
                return UninstallResult(
                    removedApplication: false,
                    removedURLs: allRemoved,
                    failures: allFailures,
                    wasCancelled: false)
            }
        }

        if !leftoverItems.isEmpty {
            let outcome = await trashBatch(leftoverItems.map(\.url))
            allRemoved.append(contentsOf: outcome.removed)
            if outcome.cancelled {
                return UninstallResult(
                    removedApplication: allRemoved.contains { $0.standardizedFileURL.path == targetAppPath },
                    removedURLs: allRemoved,
                    failures: allFailures,
                    wasCancelled: true)
            }
            allFailures.append(contentsOf: outcome.failures)
        }

        let removedApp = allRemoved.contains { $0.standardizedFileURL.path == targetAppPath }
        return UninstallResult(
            removedApplication: removedApp,
            removedURLs: allRemoved,
            failures: allFailures,
            wasCancelled: false)
    }

    /// 3-tier Trash pipeline:
    /// 1. `FileManager.trashItem` (fast, silent, handles all user-owned files & regular apps)
    /// 2. `NSWorkspace.shared.recycle` (Finder XPC service, no Automation prompt)
    /// 3. Finder AppleEvent `core/delo` (shows native macOS Touch ID / Admin dialog for App Store
    ///    and `root:wheel` bundles in `/Applications`)
    private static func trashBatchWithFallback(
        _ urls: [URL]
    ) async -> (removed: [URL], failures: [(url: URL, reason: String)], cancelled: Bool) {
        let directFailures = await Task.detached(priority: .userInitiated) {
            Trash.moveToTrash(urls)
        }.value

        let directFailedPaths = Set(directFailures.map { $0.0.standardizedFileURL.path })
        var removed = urls.filter { !directFailedPaths.contains($0.standardizedFileURL.path) }
        guard !directFailures.isEmpty else {
            return (removed, [], false)
        }

        var remaining = directFailures.map(\.0)
        var lastReasons = Dictionary(
            uniqueKeysWithValues: directFailures.map { ($0.0.standardizedFileURL.path, $0.1.localizedDescription) })

        let recycleTargets = remaining
        // Tier 2: NSWorkspace.recycle via Finder XPC.
        let recycleError: Error? = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                NSWorkspace.shared.recycle(recycleTargets) { _, error in
                    continuation.resume(returning: error)
                }
            }
        }
        var stillRemaining: [URL] = []
        for url in remaining {
            if !FileManager.default.fileExists(atPath: url.path) {
                removed.append(url)
            } else {
                stillRemaining.append(url)
                if let recycleError {
                    lastReasons[url.standardizedFileURL.path] = recycleError.localizedDescription
                }
            }
        }
        guard !stillRemaining.isEmpty else {
            return (removed, [], false)
        }
        if let error = recycleError as NSError?,
           error.code == NSUserCancelledError || error.code == -128 {
            return (removed, [], true)
        }

        // Tier 3: Finder AppleEvent `delete`, which prompts Touch ID / Admin auth when required.
        remaining = stillRemaining
        await activateFinderForAuth()
        do {
            try await Trash.deleteViaFinder(remaining)
        } catch TrashError.userCancelled {
            return (removed, [], true)
        } catch {
            let reason = error.localizedDescription
            for url in remaining {
                lastReasons[url.standardizedFileURL.path] = reason
            }
        }

        var finalFailures: [(url: URL, reason: String)] = []
        for url in remaining {
            if !FileManager.default.fileExists(atPath: url.path) {
                removed.append(url)
            } else {
                let reason = lastReasons[url.standardizedFileURL.path] ?? "Could not move to Trash."
                finalFailures.append((url: url, reason: reason))
            }
        }
        return (removed, finalFailures, false)
    }

    /// Reliably brings Finder to the foreground via LaunchServices so macOS 14+ cooperative
    /// activation does not bury Touch ID / Admin authentication prompts behind other windows.
    private static func activateFinderForAuth() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                let finderURL = NSWorkspace.shared.urlForApplication(
                    withBundleIdentifier: "com.apple.finder")
                    ?? URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: finderURL, configuration: configuration) { _, _ in
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - Matching helpers

    static func isSafeNameForMatching(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lowered = trimmed.lowercased()
        guard !genericNames.contains(lowered) else { return false }
        // Require at least 4 ASCII characters, or 2+ characters if it contains CJK / non-ASCII scripts.
        let hasNonASCII = trimmed.unicodeScalars.contains { !$0.isASCII }
        return hasNonASCII ? trimmed.count >= 2 : trimmed.count >= 4
    }

    private static func mostSpecificID(_ name: String, ids: Set<String>) -> String? {
        ids.filter { id in
            !id.isEmpty && (name == id || [".", "_", "-"].contains { name.hasPrefix(id + $0) })
        }.max { $0.count < $1.count }
    }

    static func matchesBundleIDOnly(
        name: String,
        bundleIDs: Set<String>,
        stripExtensions: [String] = []
    ) -> Bool {
        let lowered = stripTrailingExtensions(name, extensions: stripExtensions).lowercased()
        for rawID in bundleIDs {
            let id = rawID.lowercased()
            if id.isEmpty { continue }
            if lowered == id { return true }
            if lowered.hasPrefix(id + ".") { return true }
            if lowered.hasPrefix(id + "_") { return true }
            if lowered.hasPrefix(id + "-") { return true }
        }
        return false
    }

    static func matchesGroupContainer(name: String, bundleIDs: Set<String>) -> Bool {
        let lowered = name.lowercased()
        for rawID in bundleIDs {
            let id = rawID.lowercased()
            if id.isEmpty { continue }
            // Standard shapes: `<TEAMID>.<bundleID>`, `group.<bundleID>`, `<TEAMID>.group.<bundleID>`.
            if lowered == id
                || lowered == "group." + id
                || lowered.hasSuffix("." + id)
                || lowered.hasSuffix(".group." + id) {
                return true
            }
        }
        return false
    }

    static func matchesEntry(
        name: String,
        bundleIDs: Set<String>,
        appName: String,
        allowNameMatch: Bool,
        stripExtensions: [String] = []
    ) -> Bool {
        if matchesBundleIDOnly(name: name, bundleIDs: bundleIDs, stripExtensions: stripExtensions) {
            return true
        }
        guard allowNameMatch else { return false }
        let stripped = stripTrailingExtensions(name, extensions: stripExtensions).lowercased()
        let foldedApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !foldedApp.isEmpty else { return false }
        if stripped == foldedApp { return true }
        // Ignore spaces only for exact name match (e.g. "Google Chrome" vs "GoogleChrome").
        let compactEntry = stripped.filter { !$0.isWhitespace }
        let compactApp = foldedApp.filter { !$0.isWhitespace }
        return compactApp.count >= 4 && compactEntry == compactApp
    }

    private static func stripTrailingExtensions(_ name: String, extensions: [String]) -> String {
        var current = name
        let loweredExts = extensions.map { "." + $0.lowercased() }
        var strippedAny = true
        while strippedAny {
            strippedAny = false
            let lower = current.lowercased()
            for ext in loweredExts where lower.hasSuffix(ext) {
                current = String(current.dropLast(ext.count))
                strippedAny = true
                break
            }
        }
        return current
    }

    private static func listChildren(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsSubdirectoryDescendants]
        )) ?? []
    }

    private static func itemSize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileSizeKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isSymbolicLink == true { return 0 }
        if values.isRegularFile == true {
            return Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        guard values.isDirectory == true,
              let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: Array(keys),
                options: [],
                errorHandler: { _, _ in true }) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let childValues = try? file.resourceValues(forKeys: keys) else { continue }
            if childValues.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if childValues.isRegularFile == true {
                total += Int64(childValues.totalFileAllocatedSize ?? childValues.fileSize ?? 0)
            }
        }
        return total
    }

    private static func readInfoPlist(at bundleURL: URL) -> (bundleID: String?, version: String?) {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = plist as? [String: Any] else {
            return (nil, nil)
        }
        let id = dict["CFBundleIdentifier"] as? String
        let version = (dict["CFBundleShortVersionString"] as? String)
            ?? (dict["CFBundleVersion"] as? String)
        return (id, version)
    }
}
