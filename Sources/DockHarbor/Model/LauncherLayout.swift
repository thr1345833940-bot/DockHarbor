import Foundation

enum LauncherGridDensity: String, Codable, CaseIterable, Sendable {
    case relaxed
    case standard
    case compact

    var columns: Int {
        switch self {
        case .relaxed: 6
        case .standard: 7
        case .compact: 8
        }
    }

    // One cached raster serves all three ordinary icon sizes.
    static let iconRasterSize: CGFloat = 56

    var iconSize: CGFloat {
        switch self {
        case .relaxed: Self.iconRasterSize
        case .standard: 50
        case .compact: 42
        }
    }

    var labelFontSize: CGFloat {
        switch self {
        case .relaxed: 12
        case .standard: 11.5
        case .compact: 11
        }
    }

    var miniIcon2x2: CGFloat {
        switch self {
        case .relaxed: 54
        case .standard: 48
        case .compact: 40
        }
    }

    var miniIcon3x3: CGFloat {
        switch self {
        case .relaxed: 37
        case .standard: 34
        case .compact: 28
        }
    }

    var label: String {
        switch self {
        case .relaxed: String(localized: "Relaxed · 6 Columns")
        case .standard: String(localized: "Standard · 7 Columns")
        case .compact: String(localized: "Compact · 8 Columns")
        }
    }
}

struct LauncherApplication: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var path: String
    var bundleID: String?
    var name: String
    var pathBound: Bool?
    var isLarge: Bool?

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
    case small1x1, medium2x1, large2x2

    var columns: Int { self == .small1x1 ? 1 : 2 }
    var rows: Int { self == .large2x2 ? 2 : 1 }

    var label: String {
        switch self {
        case .small1x1: String(localized: "Small · 1×1")
        case .medium2x1: String(localized: "Medium · 2×1")
        case .large2x2: String(localized: "Large · 2×2")
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "small1x1", "compact1x1":
            self = .small1x1
        case "medium2x1":
            self = .medium2x1
        case "large2x2", "large3x2":
            self = .large2x2
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown LauncherFolderStyle: \(raw)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct LauncherGridPoint: Codable, Equatable, Hashable, Sendable {
    static let maximumColumns = 256
    static let maximumRows = 4096

    var isWithinBounds: Bool {
        column >= 0 && column < Self.maximumColumns && row >= 0 && row < Self.maximumRows
    }

    var column: Int
    var row: Int
}

struct LauncherFolder: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var style: LauncherFolderStyle = .small1x1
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
        case .app(let app): app.isLarge == true ? (2, 2) : (1, 1)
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
    var gridColumns: Int?
    var positions: [UUID: LauncherGridPoint] = [:]

    private enum CodingKeys: String, CodingKey {
        case version, items, extraScanPaths, gridColumns, positions
    }

    init(
        version: Int = 1,
        items: [LauncherItem] = [],
        extraScanPaths: [String] = [],
        gridColumns: Int? = nil,
        positions: [UUID: LauncherGridPoint] = [:]
    ) {
        self.version = version
        self.items = items
        self.extraScanPaths = extraScanPaths
        self.gridColumns = gridColumns
        self.positions = positions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        items = try container.decode([LauncherItem].self, forKey: .items)
        extraScanPaths = try container.decode([String].self, forKey: .extraScanPaths)
        gridColumns = try container.decodeIfPresent(Int.self, forKey: .gridColumns)
        if let rawPositions = try container.decodeIfPresent([String: LauncherGridPoint].self, forKey: .positions) {
            var decoded: [UUID: LauncherGridPoint] = [:]
            decoded.reserveCapacity(rawPositions.count)
            for (key, value) in rawPositions {
                if let uuid = UUID(uuidString: key), value.isWithinBounds {
                    decoded[uuid] = value
                }
            }
            positions = decoded
        } else {
            positions = [:]
        }
        normalizeGridCoordinates()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(items, forKey: .items)
        try container.encode(extraScanPaths, forKey: .extraScanPaths)
        try container.encodeIfPresent(gridColumns, forKey: .gridColumns)
        if !positions.isEmpty {
            let encoded = Dictionary(uniqueKeysWithValues: positions.map { ($0.key.uuidString, $0.value) })
            try container.encode(encoded, forKey: .positions)
        }
    }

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
        var moved = app
        if folderID != nil { moved.isLarge = nil }
        if let folderID, let index = items.firstIndex(where: { $0.id == folderID }),
           case .folder(var folder) = items[index] {
            let targetIndex = target.flatMap { id in folder.apps.firstIndex { $0.id == id } } ?? folder.apps.count
            folder.apps.insert(moved, at: targetIndex)
            items[index] = .folder(folder)
        } else {
            let index = target.flatMap { id in items.firstIndex { $0.id == id } } ?? items.count
            items.insert(.app(moved), at: index)
        }
    }

    mutating func removeApp(_ id: UUID) {
        positions.removeValue(forKey: id)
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
        } else if case .app(var other) = item {
            let preservedPosition = positions[target]
            removeApp(source)
            positions.removeValue(forKey: target)
            guard let index = items.firstIndex(where: { $0.id == target }) else { return }
            var mergedApp = app
            other.isLarge = nil
            mergedApp.isLarge = nil
            let created = LauncherFolder(title: title, style: .small1x1, apps: [other, mergedApp])
            items[index] = .folder(created)
            if let preservedPosition {
                positions[created.id] = preservedPosition
            }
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

    mutating func setAppLarge(_ id: UUID, large: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              case .app(var app) = items[index] else { return }
        app.isLarge = large ? true : nil
        items[index] = .app(app)
    }

    mutating func dissolve(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), case .folder(let folder) = items[index] else { return }
        let anchor = positions.removeValue(forKey: id)
        items.replaceSubrange(index...index, with: folder.apps.map(LauncherItem.app))
        if let anchor, let first = folder.apps.first {
            positions[first.id] = anchor
        }
        if let cols = gridColumns, !positions.isEmpty {
            let resolved = LauncherGridSolver.resolvePlacements(
                items: items, positions: positions, savedColumns: cols, columns: cols)
            applyPlacements(resolved, columns: cols)
        }
    }

    /// Commits a solved 2D layout back into `positions`, `gridColumns`, and row-major `items` order.
    mutating func applyPlacements(_ placements: [LauncherGridPlacement], columns: Int) {
        let cols = max(1, columns)
        gridColumns = cols
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let sorted = placements.sorted { lhs, rhs in
            if lhs.row != rhs.row { return lhs.row < rhs.row }
            return lhs.column < rhs.column
        }
        var nextPositions: [UUID: LauncherGridPoint] = [:]
        nextPositions.reserveCapacity(items.count)
        var ordered: [LauncherItem] = []
        ordered.reserveCapacity(items.count)
        var seen: Set<UUID> = []
        for placement in sorted {
            guard let item = byID[placement.id], seen.insert(placement.id).inserted else { continue }
            ordered.append(item)
            nextPositions[placement.id] = LauncherGridPoint(column: placement.column, row: placement.row)
        }
        for item in items where seen.insert(item.id).inserted {
            ordered.append(item)
        }
        items = ordered
        positions = nextPositions
    }

    /// Discard invalid coordinates only; the original item order is the automatic-layout fallback.
    mutating func normalizeGridCoordinates() {
        if let columns = gridColumns, !(1...LauncherGridPoint.maximumColumns).contains(columns) {
            gridColumns = nil
        }
        positions = positions.filter { $0.value.isWithinBounds }
        // Large icons belong to the root grid; folder popups use one cell per app.
        for index in items.indices {
            guard case .folder(var folder) = items[index], folder.apps.contains(where: { $0.isLarge != nil }) else { continue }
            for appIndex in folder.apps.indices { folder.apps[appIndex].isLarge = nil }
            items[index] = .folder(folder)
        }
        prunePositions()
    }

    mutating func prunePositions() {
        let live = Set(items.map(\.id))
        positions = positions.filter { live.contains($0.key) }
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
        var addedAny = false
        for entry in ordered {
            guard case .launch = entry.action, let url = entry.url,
                  seen.insert(url.standardizedFileURL.path).inserted else { continue }
            var app = LauncherApplication(entry)
            if let id = app.bundleID, index.bundleCount(id) > 1 { app.pathBound = true }
            items.append(.app(app))
            addedAny = true
        }
        prunePositions()
        if addedAny, let cols = gridColumns, !positions.isEmpty {
            let resolved = LauncherGridSolver.resolvePlacements(
                items: items, positions: positions, savedColumns: cols, columns: cols)
            applyPlacements(resolved, columns: cols)
        }
    }

    /// Returns a flat desktop-icon list filtered to the ordered application URLs (e.g. pinned
    /// favourites or recently launched apps), reusing existing desktop/folder `LauncherApplication`
    /// identities where available so icons and context menus stay consistent.
    func filteredApplications(matchingURLs urls: [URL], catalog: [CatalogEntry]) -> [LauncherItem] {
        let index = LauncherCatalogIndex(catalog)
        var byPath: [String: LauncherApplication] = [:]
        for app in applications {
            let direct = URL(fileURLWithPath: app.path).standardizedFileURL.path
            if byPath[direct] == nil { byPath[direct] = app }
            if let resolved = app.resolve(in: index)?.url?.standardizedFileURL.path, byPath[resolved] == nil {
                byPath[resolved] = app
            }
        }
        var catalogByPath: [String: CatalogEntry] = [:]
        for entry in catalog {
            if let path = entry.url?.standardizedFileURL.path, catalogByPath[path] == nil {
                catalogByPath[path] = entry
            }
        }

        var seen: Set<String> = []
        var result: [LauncherItem] = []
        for url in urls {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            if let existing = byPath[path] {
                result.append(.app(existing))
            } else if let entry = catalogByPath[path] {
                result.append(.app(LauncherApplication(entry)))
            } else {
                let rawName = FileManager.default.displayName(atPath: path)
                let name = rawName.hasSuffix(".app") ? String(rawName.dropLast(4)) : rawName
                result.append(.app(LauncherApplication(CatalogEntry(url: url, name: name))))
            }
        }
        return result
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
            && positions.values.allSatisfy(\.isWithinBounds)
            && (gridColumns.map { (1...LauncherGridPoint.maximumColumns).contains($0) } ?? true)
    }
}

struct LauncherGridPlacement: Equatable, Sendable {
    let id: UUID
    let column: Int
    let row: Int
    let width: Int
    let height: Int
}

struct LauncherGridDropPlacement: Equatable {
    let before: UUID?
    let insertionIndex: Int
    let placement: LauncherGridPlacement
}

enum LauncherGridLayout {
    /// Flow order is saved independently of the number of columns. A row-major occupancy
    /// search makes mixed spans fit without intersecting one another.
    static func place(_ items: [LauncherItem], columns: Int) -> [LauncherGridPlacement] {
        let columns = max(1, columns)
        var occupied: Set<Int> = []
        var firstFreeCell = 0
        var result: [LauncherGridPlacement] = []
        result.reserveCapacity(items.count)
        for item in items {
            let (placement, cells) = nextPlacement(
                for: item,
                columns: columns,
                occupied: occupied,
                startingAt: firstFreeCell)
            occupied.formUnion(cells)
            while occupied.contains(firstFreeCell) {
                firstFreeCell += 1
            }
            result.append(placement)
        }
        return result
    }

    /// Finds the exact insertion point in `items` (after removing `id`) whose resulting
    /// `place(_:columns:)` slot sits closest to `(targetCenterX, targetCenterY)` in grid cell
    /// coordinates. Evaluates all `N + 1` candidates in a single incremental pass so multi-cell
    /// folders (`2×2`, `3×2`) reach far-right slots cleanly and land exactly where previewed.
    static func bestInsertion(
        for id: UUID,
        in items: [LauncherItem],
        columns: Int,
        targetCenterX: Double,
        targetCenterY: Double
    ) -> LauncherGridDropPlacement? {
        let columns = max(1, columns)
        guard let originalIndex = items.firstIndex(where: { $0.id == id }) else { return nil }
        let dragged = items[originalIndex]
        var remaining = items
        remaining.remove(at: originalIndex)

        let draggedWidth = min(columns, dragged.span.columns)
        let draggedHeight = dragged.span.rows
        let halfW = Double(draggedWidth) / 2.0
        let halfH = Double(draggedHeight) / 2.0
        let clampedX = min(max(targetCenterX, halfW), max(halfW, Double(columns) - halfW))
        let clampedY = max(targetCenterY, halfH)

        var occupied: Set<Int> = []
        var firstFreeCell = 0
        var best: LauncherGridDropPlacement?
        var bestScore = Double.infinity
        var bestShift = Int.max

        for insertionIndex in 0...remaining.count {
            let (candidate, _) = nextPlacement(
                for: dragged,
                columns: columns,
                occupied: occupied,
                startingAt: firstFreeCell)
            let centerX = Double(candidate.column) + Double(candidate.width) / 2.0
            let centerY = Double(candidate.row) + Double(candidate.height) / 2.0
            let dx = centerX - clampedX
            let dy = centerY - clampedY
            // Weight row distance higher than column distance so dragging below a partial row
            // snaps cleanly to the trailing row rather than jumping back up to an upper row.
            let score = dx * dx + 4.0 * dy * dy
            let shift = abs(insertionIndex - originalIndex)

            if score < bestScore - 1e-9 || (abs(score - bestScore) <= 1e-9 && shift < bestShift) {
                let before = insertionIndex < remaining.count ? remaining[insertionIndex].id : nil
                best = LauncherGridDropPlacement(
                    before: before,
                    insertionIndex: insertionIndex,
                    placement: candidate)
                bestScore = score
                bestShift = shift
            }

            if insertionIndex < remaining.count {
                let (_, cells) = nextPlacement(
                    for: remaining[insertionIndex],
                    columns: columns,
                    occupied: occupied,
                    startingAt: firstFreeCell)
                occupied.formUnion(cells)
                while occupied.contains(firstFreeCell) {
                    firstFreeCell += 1
                }
            }
        }
        return best
    }

    private static func nextPlacement(
        for item: LauncherItem,
        columns: Int,
        occupied: Set<Int>,
        startingAt startCell: Int
    ) -> (LauncherGridPlacement, [Int]) {
        let width = min(columns, item.span.columns)
        let height = item.span.rows
        var cell = startCell
        while true {
            let row = cell / columns
            let column = cell % columns
            if column + width <= columns {
                var fits = true
                var cells: [Int] = []
                cells.reserveCapacity(width * height)
                outer: for y in row..<(row + height) {
                    for x in column..<(column + width) {
                        let index = y * columns + x
                        if occupied.contains(index) {
                            fits = false
                            break outer
                        }
                        cells.append(index)
                    }
                }
                if fits {
                    return (
                        LauncherGridPlacement(id: item.id, column: column, row: row, width: width, height: height),
                        cells
                    )
                }
            }
            cell += 1
        }
    }
}
