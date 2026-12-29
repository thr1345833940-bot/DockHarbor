import Foundation

struct LauncherApplication: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var path: String
    var bundleID: String?
    var name: String
    var pathBound: Bool?

    init(_ entry: CatalogEntry) {
        path = entry.url?.standardizedFileURL.path ?? ""
        bundleID = entry.bundleID
        name = entry.name
    }

    /// A path wins only when it still identifies the same bundle. A unique moved copy may
    /// reconnect, but two copies with the same identifier must not be silently substituted.
    func resolve(in catalog: [CatalogEntry]) -> CatalogEntry? {
        resolve(in: LauncherCatalogIndex(catalog))
    }

    func resolve(in index: LauncherCatalogIndex) -> CatalogEntry? {
        index.resolve(self)
    }
}

/// Pre-indexed view of a catalog so resolving many desktop entries stays O(N) instead of O(N^2).
struct LauncherCatalogIndex {
    private let byPath: [String: CatalogEntry]
    private let byBundleID: [String: [CatalogEntry]]

    init(_ catalog: [CatalogEntry]) {
        var paths: [String: CatalogEntry] = [:]
        paths.reserveCapacity(catalog.count)
        var bundles: [String: [CatalogEntry]] = [:]
        for entry in catalog {
            if let path = entry.url?.standardizedFileURL.path, paths[path] == nil {
                paths[path] = entry
            }
            if let id = entry.bundleID {
                bundles[id, default: []].append(entry)
            }
        }
        byPath = paths
        byBundleID = bundles
    }

    func resolve(_ app: LauncherApplication) -> CatalogEntry? {
        if let exact = byPath[app.path], app.bundleID == nil || exact.bundleID == app.bundleID {
            return exact
        }
        guard app.pathBound != true, let bundleID = app.bundleID,
              let matches = byBundleID[bundleID], matches.count == 1 else { return nil }
        return matches[0]
    }

    func bundleCount(_ bundleID: String) -> Int {
        byBundleID[bundleID]?.count ?? 0
    }
}

enum LauncherFolderStyle: String, Codable, CaseIterable, Sendable {
    case compact1x1, large2x2, large3x2

    var columns: Int { self == .large3x2 ? 3 : self == .large2x2 ? 2 : 1 }
    var rows: Int { self == .compact1x1 ? 1 : 2 }
    var label: String { "\(columns)×\(rows)" }
}

struct LauncherFolder: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var style: LauncherFolderStyle = .large2x2
    var apps: [LauncherApplication]
}

enum LauncherItem: Codable, Equatable, Identifiable, Sendable {
    case app(LauncherApplication)
    case folder(LauncherFolder)

    var id: UUID {
        switch self {
        case .app(let app): app.id
        case .folder(let folder): folder.id
        }
    }

    var span: (columns: Int, rows: Int) {
        switch self {
        case .app: (1, 1)
        case .folder(let folder): (folder.style.columns, folder.style.rows)
        }
    }

    var applications: [LauncherApplication] {
        switch self {
        case .app(let app): [app]
        case .folder(let folder): folder.apps
        }
    }
}

struct LauncherLayout: Codable, Equatable, Sendable {
    var version = 1
    var items: [LauncherItem] = []
    var extraScanPaths: [String] = []

    var applications: [LauncherApplication] { items.flatMap(\.applications) }

    func reference(for entry: CatalogEntry, catalog: [CatalogEntry]) -> LauncherApplication? {
        reference(for: entry, index: LauncherCatalogIndex(catalog))
    }

    func reference(for entry: CatalogEntry, index: LauncherCatalogIndex) -> LauncherApplication? {
        applications.first { $0.resolve(in: index)?.url == entry.url }
    }

    mutating func add(_ entry: CatalogEntry, catalog: [CatalogEntry], to folderID: UUID? = nil) {
        guard entry.url != nil, case .launch = entry.action else { return }
        let index = LauncherCatalogIndex(catalog)
        var app = reference(for: entry, index: index) ?? LauncherApplication(entry)
        if let id = app.bundleID, index.bundleCount(id) > 1 { app.pathBound = true }
        moveApp(app, to: folderID)
        reconcile(with: catalog)
    }

    mutating func moveApp(_ app: LauncherApplication, to folderID: UUID?, before target: UUID? = nil) {
        if target == app.id {
            if let folderID {
                if case .folder(let folder)? = items.first(where: { $0.id == folderID }),
                   folder.apps.contains(where: { $0.id == app.id }) {
                    return
                }
            } else if items.contains(where: {
                if case .app(let existing) = $0 { return existing.id == app.id }
                return false
            }) {
                return
            }
        }
        removeApp(app.id)
        if let folderID, let index = items.firstIndex(where: { $0.id == folderID }),
           case .folder(var folder) = items[index] {
            let targetIndex = target.flatMap { id in folder.apps.firstIndex { $0.id == id } } ?? folder.apps.count
            folder.apps.insert(app, at: targetIndex)
            items[index] = .folder(folder)
        } else {
            let index = target.flatMap { id in items.firstIndex { $0.id == id } } ?? items.count
            items.insert(.app(app), at: index)
        }
    }

    mutating func removeApp(_ id: UUID) {
        items.removeAll { item in
            if case .app(let app) = item { return app.id == id }
            return false
        }
        for index in items.indices {
            if case .folder(var folder) = items[index] {
                folder.apps.removeAll { $0.id == id }
                items[index] = .folder(folder)
            }
        }
    }

    mutating func merge(_ source: UUID, into target: UUID, title: String) {
        guard source != target, let app = applications.first(where: { $0.id == source }),
              let item = items.first(where: { $0.id == target }) else { return }
        if case .folder = item {
            moveApp(app, to: target)
        } else if case .app(let other) = item {
            removeApp(source)
            guard let index = items.firstIndex(where: { $0.id == target }) else { return }
            items[index] = .folder(LauncherFolder(title: title, apps: [other, app]))
        }
    }

    mutating func reorder(_ source: UUID, before target: UUID?) {
        guard source != target, let index = items.firstIndex(where: { $0.id == source }) else { return }
        let item = items.remove(at: index)
        let destination = target.flatMap { id in items.firstIndex { $0.id == id } } ?? items.count
        items.insert(item, at: destination)
    }

    mutating func updateFolder(_ folder: LauncherFolder) {
        if let index = items.firstIndex(where: { $0.id == folder.id }) { items[index] = .folder(folder) }
    }

    mutating func dissolve(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), case .folder(let folder) = items[index] else { return }
        items.replaceSubrange(index...index, with: folder.apps.map(LauncherItem.app))
    }

    mutating func reconcile(with catalog: [CatalogEntry]) {
        let index = LauncherCatalogIndex(catalog)
        let appBundleCounts = Dictionary(grouping: applications.compactMap(\.bundleID), by: { $0 })
            .mapValues(\.count)
        func updated(_ app: LauncherApplication) -> LauncherApplication {
            var result = app
            if let id = app.bundleID, index.bundleCount(id) > 1 || appBundleCounts[id, default: 0] > 1 {
                result.pathBound = true
            }
            guard let entry = result.resolve(in: index), let url = entry.url else { return result }
            result.path = url.standardizedFileURL.path
            result.bundleID = entry.bundleID ?? app.bundleID
            result.name = entry.name
            return result
        }
        items = items.map { item in
            switch item {
            case .app(let app): return .app(updated(app))
            case .folder(var folder):
                folder.apps = folder.apps.map(updated)
                return .folder(folder)
            }
        }
    }

    /// Include every installed application while preserving the user's folders and order.
    /// Temporarily missing entries remain in place so updates do not erase arrangements.
    mutating func includeInstalledApps(_ catalog: [CatalogEntry]) {
        reconcile(with: catalog)
        let index = LauncherCatalogIndex(catalog)
        let existing = Set(applications.compactMap { $0.resolve(in: index)?.url?.standardizedFileURL.path })
        var seen = existing
        let ordered = catalog.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for entry in ordered {
            guard case .launch = entry.action, let url = entry.url,
                  seen.insert(url.standardizedFileURL.path).inserted else { continue }
            var app = LauncherApplication(entry)
            if let id = app.bundleID, index.bundleCount(id) > 1 { app.pathBound = true }
            items.append(.app(app))
        }
    }

    /// Imported files must not duplicate identities or introduce a future schema.
    var isValid: Bool {
        let ids = items.map(\.id)
        let all = applications.map(\.id)
        let folderIDs = items.compactMap { item in
            if case .folder(let folder) = item { return folder.id }
            return nil
        }
        return version == 1 && Set(ids).count == ids.count && Set(all + folderIDs).count == all.count + folderIDs.count
            && applications.allSatisfy { $0.path.hasPrefix("/") && URL(fileURLWithPath: $0.path).pathExtension.lowercased() == "app" }
    }
}

struct LauncherGridPlacement: Equatable {
    let id: UUID
    let column: Int
    let row: Int
    let width: Int
    let height: Int
}

enum LauncherGridLayout {
    /// Flow order is saved independently of the number of columns. A row-major occupancy
    /// search makes mixed spans fit without intersecting one another.
    static func place(_ items: [LauncherItem], columns: Int) -> [LauncherGridPlacement] {
        let columns = max(1, columns)
        var occupied: Set<Int> = []
        var result: [LauncherGridPlacement] = []
        for item in items {
            let width = min(columns, item.span.columns)
            let height = item.span.rows
            var cell = 0
            while true {
                let row = cell / columns, column = cell % columns
                if column + width <= columns {
                    let cells = (row..<(row + height)).flatMap { y in
                        (column..<(column + width)).map { y * columns + $0 }
                    }
                    if cells.allSatisfy({ !occupied.contains($0) }) {
                        occupied.formUnion(cells)
                        result.append(LauncherGridPlacement(id: item.id, column: column, row: row, width: width, height: height))
                        break
                    }
                }
                cell += 1
            }
        }
        return result
    }
}
