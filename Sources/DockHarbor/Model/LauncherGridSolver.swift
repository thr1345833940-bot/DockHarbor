import Foundation

/// Pure-function 2D local topology solver inspired by ColorOS / Android Launcher3.
///
/// Every move or resize is solved from an immutable `basePlacements` snapshot so repeated drag
/// updates never accumulate drift, empty gaps are preserved, and unrelated items stay motionless.
enum LauncherGridSolver {
    /// Resolves `items` to non-overlapping 2D placements for `columns`.
    /// - When `positions` is empty (legacy layout without explicit coordinates), packs compactly
    ///   in row-major order via `LauncherGridLayout.place`.
    /// - When `positions` is populated, keeps every in-bounds non-overlapping saved coordinate
    ///   verbatim (even when `columns != savedColumns`) and non-destructively adapts only
    ///   out-of-bounds, colliding, or unassigned items to their nearest free slots.
    /// - Returned placements preserve the exact order of `items`.
    static func resolvePlacements(
        items: [LauncherItem],
        positions: [UUID: LauncherGridPoint],
        savedColumns: Int?,
        columns: Int
    ) -> [LauncherGridPlacement] {
        let cols = min(LauncherGridPoint.maximumColumns, max(1, columns))
        guard !positions.isEmpty else {
            return LauncherGridLayout.place(items, columns: cols)
        }

        _ = savedColumns
        var occupied: Set<LauncherGridPoint> = []
        var placedByID: [UUID: LauncherGridPlacement] = [:]
        placedByID.reserveCapacity(items.count)

        struct PendingItem {
            let item: LauncherItem
            let preferred: LauncherGridPoint?
            let order: Int
        }

        // First pass: anchor every item whose saved coordinate fits cleanly within `cols`.
        // Process in deterministic `(row, column, originalIndex)` order so ties stay stable.
        let anchoredCandidates: [(item: LauncherItem, point: LauncherGridPoint, order: Int)] =
            items.enumerated().compactMap { index, item in
                guard let point = positions[item.id], point.isWithinBounds else { return nil }
                return (item, point, index)
            }.sorted { lhs, rhs in
                if lhs.point.row != rhs.point.row { return lhs.point.row < rhs.point.row }
                if lhs.point.column != rhs.point.column { return lhs.point.column < rhs.point.column }
                return lhs.order < rhs.order
            }

        var pending: [PendingItem] = []
        for candidate in anchoredCandidates {
            let w = min(cols, max(1, candidate.item.span.columns))
            let h = max(1, candidate.item.span.rows)
            let p = candidate.point
            if p.column >= 0, p.row >= 0, p.column + w <= cols,
               isFree(column: p.column, row: p.row, width: w, height: h, occupied: occupied) {
                let placement = LauncherGridPlacement(
                    id: candidate.item.id, column: p.column, row: p.row, width: w, height: h)
                mark(placement, in: &occupied)
                placedByID[candidate.item.id] = placement
            } else {
                pending.append(PendingItem(item: candidate.item, preferred: p, order: candidate.order))
            }
        }

        for (index, item) in items.enumerated() where positions[item.id]?.isWithinBounds != true {
            pending.append(PendingItem(item: item, preferred: nil, order: index))
        }

        // Adapt out-of-bounds items near their saved coordinate (largest area first), then place
        // brand-new unassigned items into the first available row-major slot.
        let overflowed = pending.filter { $0.preferred != nil }.sorted { lhs, rhs in
            let lArea = min(cols, lhs.item.span.columns) * lhs.item.span.rows
            let rArea = min(cols, rhs.item.span.columns) * rhs.item.span.rows
            if lArea != rArea { return lArea > rArea }
            if lhs.preferred!.row != rhs.preferred!.row { return lhs.preferred!.row < rhs.preferred!.row }
            if lhs.preferred!.column != rhs.preferred!.column { return lhs.preferred!.column < rhs.preferred!.column }
            return lhs.order < rhs.order
        }
        for entry in overflowed {
            let w = min(cols, max(1, entry.item.span.columns))
            let h = max(1, entry.item.span.rows)
            let start = LauncherGridPoint(
                column: max(0, min(cols - w, entry.preferred?.column ?? 0)),
                row: max(0, entry.preferred?.row ?? 0))
            let found = nearestFreeSlot(
                from: start, width: w, height: h, columns: cols, occupied: occupied,
                directionOrder: [(-1, 0), (0, 1), (1, 0), (0, -1)])
            let placement = LauncherGridPlacement(
                id: entry.item.id, column: found.column, row: found.row, width: w, height: h)
            mark(placement, in: &occupied)
            placedByID[entry.item.id] = placement
        }

        let unassigned = pending.filter { $0.preferred == nil }.sorted { $0.order < $1.order }
        for entry in unassigned {
            let w = min(cols, max(1, entry.item.span.columns))
            let h = max(1, entry.item.span.rows)
            let found = firstRowMajorFreeSlot(width: w, height: h, columns: cols, occupied: occupied)
            let placement = LauncherGridPlacement(
                id: entry.item.id, column: found.column, row: found.row, width: w, height: h)
            mark(placement, in: &occupied)
            placedByID[entry.item.id] = placement
        }

        return items.compactMap { placedByID[$0.id] }
    }

    /// Solves dragging `draggedID` to `target` from immutable `basePlacements`:
    /// - Tier 1: Empty target rectangle -> direct placement, 0 other items move.
    /// - Tier 2: Local 1×1 slide/swap bypassing 2×1/2×2 folders, or directional 1–2 cell push-away
    ///   for multi-cell items.
    /// - Tier 3: Minimum-Manhattan-distance BFS (largest colliding items first), leaving all
    ///   unrelated items stationary.
    static func solveMove(
        draggedID: UUID,
        to target: LauncherGridPoint,
        in basePlacements: [LauncherGridPlacement],
        columns: Int
    ) -> [LauncherGridPlacement] {
        let cols = min(LauncherGridPoint.maximumColumns, max(1, columns))
        guard let dragged = basePlacements.first(where: { $0.id == draggedID }) else {
            return basePlacements
        }

        let w = min(cols, max(1, dragged.width))
        let h = max(1, dragged.height)
        let tx = max(0, min(cols - w, target.column))
        let ty = min(LauncherGridPoint.maximumRows - h, max(0, target.row))
        if tx == dragged.column && ty == dragged.row && w == dragged.width && h == dragged.height {
            return basePlacements
        }

        let placedDragged = LauncherGridPlacement(
            id: draggedID, column: tx, row: ty, width: w, height: h)
        let others = basePlacements.filter { $0.id != draggedID }
        let colliding = others.filter { intersects($0, placedDragged) }

        // Tier 1: target footprint is completely empty.
        if colliding.isEmpty {
            return replace(in: basePlacements, updates: [draggedID: placedDragged])
        }

        let dx = tx - dragged.column
        let dy = ty - dragged.row

        // Tier 2A: 1×1 onto a single 1×1 item — local slide or swap bypassing 2×1/2×2 folders.
        if w == 1 && h == 1, colliding.count == 1,
           let victim = colliding.first, victim.width == 1 && victim.height == 1 {
            if let updates = solveSingleCellLocalMove(
                dragged: dragged,
                placedDragged: placedDragged,
                victim: victim,
                others: others,
                columns: cols
            ) {
                return replace(in: basePlacements, updates: updates)
            }
        }

        // Tier 2B: directional local push-away (1–2 cells along push / vacated directions).
        let directions = pushDirections(dx: dx, dy: dy)
        let staticOthers = others.filter { candidate in !colliding.contains(where: { $0.id == candidate.id }) }
        if let updates = solveDirectionalPushAway(
            placedDragged: placedDragged,
            colliding: colliding,
            staticOthers: staticOthers,
            directions: directions,
            columns: cols
        ) {
            return replace(in: basePlacements, updates: updates)
        }

        // Tier 3: minimum-Manhattan-distance BFS fallback for colliding items (largest area first).
        let updates = solveMinimumDisplacementBFS(
            placedDragged: placedDragged,
            colliding: colliding,
            staticOthers: staticOthers,
            directions: directions,
            columns: cols)
        return replace(in: basePlacements, updates: updates)
    }

    /// Solves resizing `folderID` in place to `newSpan` from `basePlacements`:
    /// - If expanding past the right edge of `columns`, shifts left to `columns - newWidth`.
    /// - Displaces only directly colliding neighbors via local push-away / BFS without reflowing
    ///   unrelated icons.
    static func solveResize(
        folderID: UUID,
        newSpan: (columns: Int, rows: Int),
        in basePlacements: [LauncherGridPlacement],
        columns: Int
    ) -> [LauncherGridPlacement] {
        let cols = min(LauncherGridPoint.maximumColumns, max(1, columns))
        guard let folder = basePlacements.first(where: { $0.id == folderID }) else {
            return basePlacements
        }

        let newW = min(cols, max(1, newSpan.columns))
        let newH = max(1, newSpan.rows)
        let clampedCol = max(0, min(cols - newW, folder.column))
        let targetRow = max(0, folder.row)
        let resized = LauncherGridPlacement(
            id: folderID, column: clampedCol, row: targetRow, width: newW, height: newH)

        let others = basePlacements.filter { $0.id != folderID }
        let colliding = others.filter { intersects($0, resized) }
        if colliding.isEmpty {
            return replace(in: basePlacements, updates: [folderID: resized])
        }

        let shiftedLeft = clampedCol < folder.column
        let directions: [(Int, Int)] = shiftedLeft
            ? [(-1, 0), (0, 1), (1, 0), (0, -1)]
            : [(1, 0), (0, 1), (-1, 0), (0, -1)]

        let staticOthers = others.filter { candidate in !colliding.contains(where: { $0.id == candidate.id }) }
        if let updates = solveDirectionalPushAway(
            placedDragged: resized,
            colliding: colliding,
            staticOthers: staticOthers,
            directions: directions,
            columns: cols
        ) {
            return replace(in: basePlacements, updates: updates)
        }

        let updates = solveMinimumDisplacementBFS(
            placedDragged: resized,
            colliding: colliding,
            staticOthers: staticOthers,
            directions: directions,
            columns: cols)
        return replace(in: basePlacements, updates: updates)
    }

    // MARK: - Tier 2A: 1×1 local slide / swap bypassing multi-cell folders

    private static func solveSingleCellLocalMove(
        dragged: LauncherGridPlacement,
        placedDragged: LauncherGridPlacement,
        victim: LauncherGridPlacement,
        others: [LauncherGridPlacement],
        columns: Int
    ) -> [UUID: LauncherGridPlacement]? {
        let tx = placedDragged.column
        let ty = placedDragged.row
        let ox = dragged.column
        let oy = dragged.row

        var multiCellOccupied: Set<LauncherGridPoint> = []
        var singleCellByPoint: [LauncherGridPoint: LauncherGridPlacement] = [:]
        for item in others {
            if item.width > 1 || item.height > 1 {
                mark(item, in: &multiCellOccupied)
            } else {
                singleCellByPoint[LauncherGridPoint(column: item.column, row: item.row)] = item
            }
        }

        // Same-row drag: slide only the intervening 1×1 items on this row toward the vacated
        // origin, hopping cleanly over any 2×1 / 2×2 folder without moving it.
        if oy == ty {
            let step = ox < tx ? -1 : 1
            var slots: [Int] = []
            var col = tx
            while true {
                let pt = LauncherGridPoint(column: col, row: ty)
                if !multiCellOccupied.contains(pt) {
                    slots.append(col)
                }
                if col == ox { break }
                col += step
            }
            if slots.count >= 2 {
                var updates: [UUID: LauncherGridPlacement] = [placedDragged.id: placedDragged]
                var index = 0
                while index + 1 < slots.count {
                    let fromPoint = LauncherGridPoint(column: slots[index], row: ty)
                    guard let occupant = singleCellByPoint[fromPoint] else { break }
                    let destCol = slots[index + 1]
                    updates[occupant.id] = LauncherGridPlacement(
                        id: occupant.id, column: destCol, row: ty, width: 1, height: 1)
                    // Stop sliding as soon as we land on an already-empty slot!
                    let destPoint = LauncherGridPoint(column: destCol, row: ty)
                    if singleCellByPoint[destPoint] == nil {
                        break
                    }
                    index += 1
                }
                return updates
            }
        }

        // Cross-row (or fallback): try sliding victim 1 cell into an immediately adjacent free
        // slot, never touching multi-cell folders.
        var occupied = multiCellOccupied
        for item in others where item.id != victim.id {
            mark(item, in: &occupied)
        }
        mark(placedDragged, in: &occupied)

        for (dc, dr) in pushDirections(dx: tx - ox, dy: ty - oy) {
            let nc = victim.column + dc
            let nr = victim.row + dr
            guard nc >= 0, nc < columns, nr >= 0 else { continue }
            if !occupied.contains(LauncherGridPoint(column: nc, row: nr)) {
                return [
                    placedDragged.id: placedDragged,
                    victim.id: LauncherGridPlacement(
                        id: victim.id, column: nc, row: nr, width: 1, height: 1),
                ]
            }
        }

        // Direct 1-to-1 swap with the vacated origin (guaranteed free since both are 1×1).
        let originPoint = LauncherGridPoint(column: ox, row: oy)
        if !occupied.contains(originPoint) {
            return [
                placedDragged.id: placedDragged,
                victim.id: LauncherGridPlacement(
                    id: victim.id, column: ox, row: oy, width: 1, height: 1),
            ]
        }

        return nil
    }

    // MARK: - Tier 2B: Directional 1–2 cell push-away

    private static func solveDirectionalPushAway(
        placedDragged: LauncherGridPlacement,
        colliding: [LauncherGridPlacement],
        staticOthers: [LauncherGridPlacement],
        directions: [(Int, Int)],
        columns: Int
    ) -> [UUID: LauncherGridPlacement]? {
        var staticOccupied: Set<LauncherGridPoint> = []
        mark(placedDragged, in: &staticOccupied)
        for item in staticOthers {
            mark(item, in: &staticOccupied)
        }

        let orderedColliding = colliding.sorted { lhs, rhs in
            let lArea = lhs.width * lhs.height
            let rArea = rhs.width * rhs.height
            if lArea != rArea { return lArea > rArea }
            if lhs.row != rhs.row { return lhs.row < rhs.row }
            return lhs.column < rhs.column
        }

        // First try uniform 1-cell or 2-cell translation of the collided group along each direction,
        // then per-item 1..2 cell shift along that same direction.
        for (dc, dr) in directions {
            for uniformStep in 1...2 {
                var trialOccupied = staticOccupied
                var updates: [UUID: LauncherGridPlacement] = [placedDragged.id: placedDragged]
                var allFit = true
                for item in orderedColliding {
                    let nc = item.column + dc * uniformStep
                    let nr = item.row + dr * uniformStep
                    guard nc >= 0, nc + item.width <= columns, nr >= 0,
                          isFree(column: nc, row: nr, width: item.width, height: item.height, occupied: trialOccupied)
                    else {
                        allFit = false
                        break
                    }
                    let moved = LauncherGridPlacement(
                        id: item.id, column: nc, row: nr, width: item.width, height: item.height)
                    mark(moved, in: &trialOccupied)
                    updates[item.id] = moved
                }
                if allFit { return updates }
            }

            // Per-item minimal 1..2 cell shift along `(dc, dr)` (helpful when a 2×2 covers both
            // edge-adjacent and interior 1×1 icons that need different step lengths 1 vs 2).
            var trialOccupied = staticOccupied
            var updates: [UUID: LauncherGridPlacement] = [placedDragged.id: placedDragged]
            var allFit = true
            for item in orderedColliding {
                var placedItem: LauncherGridPlacement?
                for step in 1...2 {
                    let nc = item.column + dc * step
                    let nr = item.row + dr * step
                    if nc >= 0, nc + item.width <= columns, nr >= 0,
                       isFree(column: nc, row: nr, width: item.width, height: item.height, occupied: trialOccupied) {
                        placedItem = LauncherGridPlacement(
                            id: item.id, column: nc, row: nr, width: item.width, height: item.height)
                        break
                    }
                }
                guard let placedItem else {
                    allFit = false
                    break
                }
                mark(placedItem, in: &trialOccupied)
                updates[item.id] = placedItem
            }
            if allFit { return updates }
        }
        return nil
    }

    // MARK: - Tier 3: Minimum-Manhattan-distance BFS fallback

    private static func solveMinimumDisplacementBFS(
        placedDragged: LauncherGridPlacement,
        colliding: [LauncherGridPlacement],
        staticOthers: [LauncherGridPlacement],
        directions: [(Int, Int)],
        columns: Int
    ) -> [UUID: LauncherGridPlacement] {
        var occupied: Set<LauncherGridPoint> = []
        mark(placedDragged, in: &occupied)
        for item in staticOthers {
            mark(item, in: &occupied)
        }

        let orderedColliding = colliding.sorted { lhs, rhs in
            let lArea = lhs.width * lhs.height
            let rArea = rhs.width * rhs.height
            if lArea != rArea { return lArea > rArea }
            if lhs.row != rhs.row { return lhs.row < rhs.row }
            return lhs.column < rhs.column
        }

        var updates: [UUID: LauncherGridPlacement] = [placedDragged.id: placedDragged]
        for item in orderedColliding {
            let start = LauncherGridPoint(
                column: max(0, min(columns - item.width, item.column)),
                row: max(0, item.row))
            let slot = nearestFreeSlot(
                from: start,
                width: item.width,
                height: item.height,
                columns: columns,
                occupied: occupied,
                directionOrder: directions)
            let moved = LauncherGridPlacement(
                id: item.id, column: slot.column, row: slot.row, width: item.width, height: item.height)
            mark(moved, in: &occupied)
            updates[item.id] = moved
        }
        return updates
    }

    // MARK: - Grid primitives

    private static func pushDirections(dx: Int, dy: Int) -> [(Int, Int)] {
        var dirs: [(Int, Int)] = []
        func appendUnique(_ d: (Int, Int)) {
            guard d != (0, 0), !dirs.contains(where: { $0 == d }) else { return }
            dirs.append(d)
        }
        let sx = dx == 0 ? 0 : (dx > 0 ? 1 : -1)
        let sy = dy == 0 ? 0 : (dy > 0 ? 1 : -1)
        if abs(dx) >= abs(dy) {
            appendUnique((sx, 0))
            appendUnique((-sx, 0))
            appendUnique((0, sy))
            appendUnique((0, -sy))
        } else {
            appendUnique((0, sy))
            appendUnique((0, -sy))
            appendUnique((sx, 0))
            appendUnique((-sx, 0))
        }
        for fallback in [(0, 1), (1, 0), (-1, 0), (0, -1)] {
            appendUnique(fallback)
        }
        return dirs
    }

    private static func nearestFreeSlot(
        from start: LauncherGridPoint,
        width: Int,
        height: Int,
        columns: Int,
        occupied: Set<LauncherGridPoint>,
        directionOrder: [(Int, Int)]
    ) -> LauncherGridPoint {
        let maxCol = max(0, columns - width)
        let clampedStart = LauncherGridPoint(
            column: max(0, min(maxCol, start.column)),
            row: max(0, start.row))

        if isFree(column: clampedStart.column, row: clampedStart.row, width: width, height: height, occupied: occupied) {
            return clampedStart
        }

        var visited: Set<LauncherGridPoint> = [clampedStart]
        var queue: [LauncherGridPoint] = [clampedStart]
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for (dc, dr) in directionOrder {
                let nc = current.column + dc
                let nr = current.row + dr
                guard nc >= 0, nc <= maxCol, nr >= 0 else { continue }
                let next = LauncherGridPoint(column: nc, row: nr)
                guard visited.insert(next).inserted else { continue }
                if isFree(column: nc, row: nr, width: width, height: height, occupied: occupied) {
                    return next
                }
                queue.append(next)
            }
        }
        return firstRowMajorFreeSlot(width: width, height: height, columns: columns, occupied: occupied)
    }

    private static func firstRowMajorFreeSlot(
        width: Int,
        height: Int,
        columns: Int,
        occupied: Set<LauncherGridPoint>
    ) -> LauncherGridPoint {
        let maxCol = max(0, columns - width)
        var row = 0
        while true {
            for col in 0...maxCol {
                if isFree(column: col, row: row, width: width, height: height, occupied: occupied) {
                    return LauncherGridPoint(column: col, row: row)
                }
            }
            row += 1
        }
    }

    private static func intersects(_ a: LauncherGridPlacement, _ b: LauncherGridPlacement) -> Bool {
        a.column < b.column + b.width
            && a.column + a.width > b.column
            && a.row < b.row + b.height
            && a.row + a.height > b.row
    }

    private static func isFree(
        column: Int,
        row: Int,
        width: Int,
        height: Int,
        occupied: Set<LauncherGridPoint>
    ) -> Bool {
        for y in row..<(row + height) {
            for x in column..<(column + width) {
                if occupied.contains(LauncherGridPoint(column: x, row: y)) {
                    return false
                }
            }
        }
        return true
    }

    private static func mark(_ placement: LauncherGridPlacement, in occupied: inout Set<LauncherGridPoint>) {
        for y in placement.row..<(placement.row + placement.height) {
            for x in placement.column..<(placement.column + placement.width) {
                occupied.insert(LauncherGridPoint(column: x, row: y))
            }
        }
    }

    private static func replace(
        in base: [LauncherGridPlacement],
        updates: [UUID: LauncherGridPlacement]
    ) -> [LauncherGridPlacement] {
        base.map { updates[$0.id] ?? $0 }
    }
}
