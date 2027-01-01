import Foundation
import Testing
@testable import DockHarbor

private func solverEntry(_ name: String) -> CatalogEntry {
    var entry = CatalogEntry(url: URL(fileURLWithPath: "/Applications/\(name).app"), name: name)
    entry.bundleID = "test.solver.\(name.lowercased())"
    return entry
}

private func assertNoOverlaps(_ placements: [LauncherGridPlacement], columns: Int) {
    var cells: Set<LauncherGridPoint> = []
    for p in placements {
        #expect(p.column >= 0)
        #expect(p.row >= 0)
        #expect(p.column + p.width <= columns)
        for y in p.row..<(p.row + p.height) {
            for x in p.column..<(p.column + p.width) {
                #expect(cells.insert(LauncherGridPoint(column: x, row: y)).inserted)
            }
        }
    }
}

@Suite struct LauncherGridSolverTests {
    @Test func legacyJSONDecodesCompactAndLarge3x2AndMissingPositionsCleanly() throws {
        let f1ID = UUID()
        let f2ID = UUID()
        let appID = UUID()
        let json = """
        {
          "version": 1,
          "extraScanPaths": [],
          "items": [
            {
              "folder": {
                "_0": {
                  "id": "\(f1ID.uuidString)",
                  "title": "CompactOld",
                  "style": "compact1x1",
                  "apps": []
                }
              }
            },
            {
              "folder": {
                "_0": {
                  "id": "\(f2ID.uuidString)",
                  "title": "LargeOld",
                  "style": "large3x2",
                  "apps": []
                }
              }
            },
            {
              "app": {
                "_0": {
                  "id": "\(appID.uuidString)",
                  "path": "/Applications/Alpha.app",
                  "name": "Alpha"
                }
              }
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(LauncherLayout.self, from: Data(json.utf8))
        #expect(decoded.isValid)
        #expect(decoded.gridColumns == nil)
        #expect(decoded.positions.isEmpty)
        guard case .folder(let first) = decoded.items[0],
              case .folder(let second) = decoded.items[1] else {
            Issue.record("Expected two decoded folders")
            return
        }
        #expect(first.style == .small1x1)
        #expect(second.style == .large2x2)

        // New & merged folders default to small1x1.
        let fresh = LauncherFolder(title: "Fresh", apps: [])
        #expect(fresh.style == .small1x1)

        // Positions round-trip cleanly as JSON object keyed by UUID string.
        var withPositions = decoded
        withPositions.gridColumns = 7
        withPositions.positions[appID] = LauncherGridPoint(column: 4, row: 1)
        let reencoded = try JSONEncoder().encode(withPositions)
        let roundTripped = try JSONDecoder().decode(LauncherLayout.self, from: reencoded)
        #expect(roundTripped == withPositions)
    }

    @Test func directDropIntoEmptySlotMovesZeroOtherItems() {
        let a = UUID(), b = UUID(), folder = UUID()
        let base = [
            LauncherGridPlacement(id: a, column: 0, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: folder, column: 1, row: 0, width: 2, height: 2),
            LauncherGridPlacement(id: b, column: 3, row: 0, width: 1, height: 1),
        ]

        // Move `a` into empty slot (5, 1). Neither `folder` nor `b` may move.
        let solved = LauncherGridSolver.solveMove(
            draggedID: a, to: LauncherGridPoint(column: 5, row: 1), in: base, columns: 6)
        assertNoOverlaps(solved, columns: 6)
        #expect(solved.first(where: { $0.id == a }) == LauncherGridPlacement(id: a, column: 5, row: 1, width: 1, height: 1))
        #expect(solved.first(where: { $0.id == folder }) == base[1])
        #expect(solved.first(where: { $0.id == b }) == base[2])
    }

    @Test func singleCellDragBypassesLargeFolderWithoutDisturbingIt() {
        let a = UUID(), b = UUID(), c = UUID(), folder = UUID(), unrelated = UUID()
        // Row 0: [A(0,0), Folder 2×2(1..2,0..1), B(3,0), C(4,0)], Row 2: [Unrelated(0,2)]
        let base = [
            LauncherGridPlacement(id: a, column: 0, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: folder, column: 1, row: 0, width: 2, height: 2),
            LauncherGridPlacement(id: b, column: 3, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: c, column: 4, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: unrelated, column: 0, row: 2, width: 1, height: 1),
        ]

        // Drag A across the 2×2 folder onto B at (3,0): A lands at (3,0), B hops over the folder
        // into A's vacated (0,0), while the 2×2 folder, C, and unrelated stay completely still.
        let solved = LauncherGridSolver.solveMove(
            draggedID: a, to: LauncherGridPoint(column: 3, row: 0), in: base, columns: 6)
        assertNoOverlaps(solved, columns: 6)
        #expect(solved.first(where: { $0.id == a }) == LauncherGridPlacement(id: a, column: 3, row: 0, width: 1, height: 1))
        #expect(solved.first(where: { $0.id == b }) == LauncherGridPlacement(id: b, column: 0, row: 0, width: 1, height: 1))
        #expect(solved.first(where: { $0.id == folder }) == base[1])
        #expect(solved.first(where: { $0.id == c }) == base[3])
        #expect(solved.first(where: { $0.id == unrelated }) == base[4])
    }

    @Test func largeFolderDragPushesCollidedIconsLocallyAndLeavesUnrelatedStationary() {
        let folder = UUID()
        let v1 = UUID(), v2 = UUID(), v3 = UUID(), v4 = UUID()
        let bystander = UUID()
        let base = [
            LauncherGridPlacement(id: folder, column: 0, row: 0, width: 2, height: 2),
            LauncherGridPlacement(id: v1, column: 2, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: v2, column: 3, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: v3, column: 2, row: 1, width: 1, height: 1),
            LauncherGridPlacement(id: v4, column: 3, row: 1, width: 1, height: 1),
            LauncherGridPlacement(id: bystander, column: 5, row: 2, width: 1, height: 1),
        ]

        // Drag 2×2 folder onto (2,0) where v1..v4 sit.
        let solved = LauncherGridSolver.solveMove(
            draggedID: folder, to: LauncherGridPoint(column: 2, row: 0), in: base, columns: 6)
        assertNoOverlaps(solved, columns: 6)
        #expect(solved.first(where: { $0.id == folder }) == LauncherGridPlacement(id: folder, column: 2, row: 0, width: 2, height: 2))
        // Unrelated bystander never moves.
        #expect(solved.first(where: { $0.id == bystander }) == base[5])
        // All 4 collided items should relocate locally (e.g. shifted right by 2 or into vacated left).
        for vid in [v1, v2, v3, v4] {
            let before = base.first(where: { $0.id == vid })!
            let after = solved.first(where: { $0.id == vid })!
            let manhattan = abs(after.column - before.column) + abs(after.row - before.row)
            #expect(manhattan <= 2)
        }
    }

    @Test func bfsFallbackDisplacesCollidedItemsWithoutMovingBystandersWhenFullyPacked() {
        let folder = UUID()
        // Fill a 4-column × 3-row grid completely around folder at (0,0), then drag folder to (2,0).
        var base = [LauncherGridPlacement(id: folder, column: 0, row: 0, width: 2, height: 2)]
        var victims: Set<UUID> = []
        var bystanders: [UUID: LauncherGridPlacement] = [:]
        for row in 0..<3 {
            for col in 0..<4 {
                if row < 2 && col < 2 { continue }
                let id = UUID()
                let p = LauncherGridPlacement(id: id, column: col, row: row, width: 1, height: 1)
                base.append(p)
                if row < 2 && col >= 2 { victims.insert(id) }
                else { bystanders[id] = p }
            }
        }

        let solved = LauncherGridSolver.solveMove(
            draggedID: folder, to: LauncherGridPoint(column: 2, row: 0), in: base, columns: 4)
        assertNoOverlaps(solved, columns: 4)
        #expect(solved.first(where: { $0.id == folder }) == LauncherGridPlacement(id: folder, column: 2, row: 0, width: 2, height: 2))
        // Every non-colliding bystander in row 2 remains completely stationary!
        for (id, expected) in bystanders {
            #expect(solved.first(where: { $0.id == id }) == expected)
        }
        // All 4 victims relocate into the vacated 2×2 area at (0..1, 0..1).
        for vid in victims {
            let p = solved.first(where: { $0.id == vid })!
            #expect(p.column < 2 && p.row < 2)
        }
    }

    @Test func resizeAtRightEdgeShiftsFolderLeftAndPushesOnlyCollidingNeighbors() {
        let folder = UUID()
        let leftNeighbor = UUID(), belowNeighbor = UUID(), belowLeftNeighbor = UUID(), farAway = UUID()
        // 5-column grid; folder is 1×1 at far-right column 4, row 0.
        let base = [
            LauncherGridPlacement(id: farAway, column: 0, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: leftNeighbor, column: 3, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: folder, column: 4, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: belowLeftNeighbor, column: 3, row: 1, width: 1, height: 1),
            LauncherGridPlacement(id: belowNeighbor, column: 4, row: 1, width: 1, height: 1),
        ]

        // Expand 1×1 -> 2×2 at column 4 on a 5-column grid: must clamp left to column 3 (3..4, 0..1)
        // and displace only the 3 colliding neighbors, leaving `farAway` at (0,0) untouched.
        let solved = LauncherGridSolver.solveResize(
            folderID: folder, newSpan: (2, 2), in: base, columns: 5)
        assertNoOverlaps(solved, columns: 5)
        #expect(solved.first(where: { $0.id == folder }) == LauncherGridPlacement(id: folder, column: 3, row: 0, width: 2, height: 2))
        #expect(solved.first(where: { $0.id == farAway }) == base[0])
    }

    @Test func columnCountChangePreservesInBoundsCoordinatesAndAdaptsOnlyOverflowedItems() {
        let apps = ["A", "B", "C", "D", "E"].map { LauncherApplication(solverEntry($0)) }
        let items = apps.map(LauncherItem.app)
        // Saved on a 6-column grid with an intentional gap at (1,0), and D/E at columns 4 & 5.
        let positions: [UUID: LauncherGridPoint] = [
            apps[0].id: LauncherGridPoint(column: 0, row: 0),
            apps[1].id: LauncherGridPoint(column: 2, row: 0), // intentional gap at (1,0)
            apps[2].id: LauncherGridPoint(column: 0, row: 1),
            apps[3].id: LauncherGridPoint(column: 4, row: 0), // overflows when narrowed to 4 cols
            apps[4].id: LauncherGridPoint(column: 5, row: 0), // overflows when narrowed to 4 cols
        ]

        // Same columns (6): every saved coordinate including the gap is honored verbatim.
        let exact = LauncherGridSolver.resolvePlacements(
            items: items, positions: positions, savedColumns: 6, columns: 6)
        assertNoOverlaps(exact, columns: 6)
        for app in apps {
            let p = exact.first(where: { $0.id == app.id })!
            #expect(LauncherGridPoint(column: p.column, row: p.row) == positions[app.id])
        }

        // Narrowed to 4 columns: A, B, C keep their exact saved coordinates; only D & E adapt.
        let narrowed = LauncherGridSolver.resolvePlacements(
            items: items, positions: positions, savedColumns: 6, columns: 4)
        assertNoOverlaps(narrowed, columns: 4)
        #expect(narrowed.first(where: { $0.id == apps[0].id }) == LauncherGridPlacement(id: apps[0].id, column: 0, row: 0, width: 1, height: 1))
        #expect(narrowed.first(where: { $0.id == apps[1].id }) == LauncherGridPlacement(id: apps[1].id, column: 2, row: 0, width: 1, height: 1))
        #expect(narrowed.first(where: { $0.id == apps[2].id }) == LauncherGridPlacement(id: apps[2].id, column: 0, row: 1, width: 1, height: 1))
        #expect(narrowed.first(where: { $0.id == apps[3].id })!.column < 4)
        #expect(narrowed.first(where: { $0.id == apps[4].id })!.column < 4)
    }

    @Test func mergePreservesTargetPositionAndDefaultsToSmall1x1() {
        let entries = ["Alpha", "Beta"].map(solverEntry)
        let apps = entries.map(LauncherApplication.init)
        var layout = LauncherLayout(
            items: apps.map(LauncherItem.app),
            gridColumns: 6,
            positions: [
                apps[0].id: LauncherGridPoint(column: 0, row: 0),
                apps[1].id: LauncherGridPoint(column: 4, row: 1),
            ])

        layout.merge(apps[0].id, into: apps[1].id, title: "Tools")
        guard case .folder(let folder)? = layout.items.first else {
            Issue.record("Expected merged folder")
            return
        }
        #expect(folder.style == .small1x1)
        #expect(layout.positions[folder.id] == LauncherGridPoint(column: 4, row: 1))
        #expect(layout.positions[apps[0].id] == nil)
        #expect(layout.positions[apps[1].id] == nil)
    }

    @Test(arguments: 1...8)
    func TH08GridSequence(columns: Int) throws {
        let id0 = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let id1 = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let id2 = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000003"))
        let id3 = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000004"))
        let unknownID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000099"))
        let expectedIDs: Set<UUID> = [id0, id1, id2, id3]

        func verify(_ placements: [LauncherGridPlacement], step: String) {
            #expect(placements.count == 4, "columns=\(columns) step=\(step)")
            #expect(Set(placements.map(\.id)) == expectedIDs, "columns=\(columns) step=\(step)")
            var occupied: Set<LauncherGridPoint> = []
            for p in placements {
                #expect(p.column >= 0 && p.row >= 0, "columns=\(columns) step=\(step)")
                #expect(p.width >= 1 && p.height >= 1, "columns=\(columns) step=\(step)")
                for y in p.row..<(p.row + p.height) {
                    for x in p.column..<(p.column + p.width) {
                        #expect(x >= 0 && x < columns, "columns=\(columns) step=\(step) cell=(\(x),\(y))")
                        #expect(occupied.insert(LauncherGridPoint(column: x, row: y)).inserted,
                                "columns=\(columns) step=\(step) overlap=(\(x),\(y))")
                    }
                }
            }
        }

        let base = [
            LauncherGridPlacement(id: id0, column: 0, row: 0, width: 1, height: 1),
            LauncherGridPlacement(id: id1, column: 0, row: 1, width: 1, height: 1),
            LauncherGridPlacement(id: id2, column: 0, row: 2, width: 1, height: 1),
            LauncherGridPlacement(id: id3, column: 0, row: 3, width: 1, height: 1),
        ]

        let step1 = LauncherGridSolver.solveMove(
            draggedID: id0, to: LauncherGridPoint(column: columns - 1, row: 1), in: base, columns: columns)
        verify(step1, step: "moveToLastColRow1")

        let step2 = LauncherGridSolver.solveResize(
            folderID: id0, newSpan: (2, 2), in: step1, columns: columns)
        verify(step2, step: "expand2x2")
        let expanded = try #require(step2.first(where: { $0.id == id0 }))
        #expect(expanded.width == min(2, columns), "columns=\(columns)")
        #expect(expanded.height == 2, "columns=\(columns)")

        let step3 = LauncherGridSolver.solveResize(
            folderID: id0, newSpan: (1, 1), in: step2, columns: columns)
        verify(step3, step: "shrink1x1")
        let shrunk = try #require(step3.first(where: { $0.id == id0 }))
        #expect(shrunk.width == 1 && shrunk.height == 1, "columns=\(columns)")

        let step4 = LauncherGridSolver.solveMove(
            draggedID: id0, to: LauncherGridPoint(column: 0, row: 0), in: step3, columns: columns)
        verify(step4, step: "returnOrigin")
        let returned = try #require(step4.first(where: { $0.id == id0 }))
        #expect(returned.column == 0 && returned.row == 0, "columns=\(columns)")

        #expect(LauncherGridSolver.solveMove(
            draggedID: unknownID, to: LauncherGridPoint(column: 0, row: 0), in: step4, columns: columns) == step4)
        #expect(LauncherGridSolver.solveResize(
            folderID: unknownID, newSpan: (2, 2), in: step4, columns: columns) == step4)
    }
}
