import SwiftUI

/// Pure deterministic 2D dense-packing solver matching CSS `grid-auto-flow: dense`.
/// Scans row by row, column by column for the earliest free rectangle fitting each tile's span.
public enum ToolboxBentoSolver {
    public struct Placement: Equatable, Sendable {
        public let column: Int
        public let row: Int
        public let colSpan: Int
        public let rowSpan: Int
    }

    public struct Result: Equatable, Sendable {
        public let placements: [Placement]
        public let totalRows: Int
    }

    public static func solve(spans: [(columns: Int, rows: Int)], columns rawColumns: Int) -> Result {
        let cols = max(1, rawColumns)
        var occupied: [[Bool]] = []
        var placements: [Placement] = []
        placements.reserveCapacity(spans.count)

        func ensureRows(_ count: Int) {
            while occupied.count < count {
                occupied.append(Array(repeating: false, count: cols))
            }
        }

        func canPlace(row: Int, col: Int, colSpan: Int, rowSpan: Int) -> Bool {
            guard col + colSpan <= cols else { return false }
            ensureRows(row + rowSpan)
            for r in row..<(row + rowSpan) {
                for c in col..<(col + colSpan) {
                    if occupied[r][c] { return false }
                }
            }
            return true
        }

        for span in spans {
            let colSpan = max(1, min(span.columns, cols))
            let rowSpan = max(1, span.rows)
            var placed = false
            var row = 0
            while !placed {
                for col in 0...(cols - colSpan) {
                    if canPlace(row: row, col: col, colSpan: colSpan, rowSpan: rowSpan) {
                        for r in row..<(row + rowSpan) {
                            for c in col..<(col + colSpan) {
                                occupied[r][c] = true
                            }
                        }
                        placements.append(Placement(column: col, row: row, colSpan: colSpan, rowSpan: rowSpan))
                        placed = true
                        break
                    }
                }
                if !placed { row += 1 }
            }
        }

        let totalRows = placements.map { $0.row + $0.rowSpan }.max() ?? 0
        return Result(placements: placements, totalRows: totalRows)
    }
}

private struct ToolboxTileSizeKey: LayoutValueKey {
    static let defaultValue: ToolboxTileSize = .wide
}

extension View {
    func toolboxTileSize(_ size: ToolboxTileSize) -> some View {
        layoutValue(key: ToolboxTileSizeKey.self, value: size)
    }
}

/// Adaptive 6-column (4-column when narrow) Control Center Bento grid supporting 1×1, 2×1, and 2×2
/// tiles with dense auto-packing and smooth SwiftUI layout animations.
struct ToolboxBentoLayout: Layout {
    var rowHeight: CGFloat = 74
    var spacing: CGFloat = 9
    var wideBreakpoint: CGFloat = 520

    private func columnCount(for width: CGFloat) -> Int {
        width >= wideBreakpoint ? 6 : 4
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return CGSize(width: proposal.width ?? 0, height: 0) }
        let width = max(1, proposal.width ?? 600)
        let cols = columnCount(for: width)
        let spans = subviews.map { subview -> (Int, Int) in
            let size = subview[ToolboxTileSizeKey.self]
            return (size.columns, size.rows)
        }
        let solved = ToolboxBentoSolver.solve(spans: spans, columns: cols)
        let rows = solved.totalRows
        let height = rows > 0 ? CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * spacing : 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let cols = columnCount(for: bounds.width)
        let colWidth = (bounds.width - spacing * CGFloat(max(0, cols - 1))) / CGFloat(cols)
        let spans = subviews.map { subview -> (Int, Int) in
            let size = subview[ToolboxTileSizeKey.self]
            return (size.columns, size.rows)
        }
        let solved = ToolboxBentoSolver.solve(spans: spans, columns: cols)
        for (subview, placement) in zip(subviews, solved.placements) {
            let x = bounds.minX + CGFloat(placement.column) * (colWidth + spacing)
            let y = bounds.minY + CGFloat(placement.row) * (rowHeight + spacing)
            let w = CGFloat(placement.colSpan) * colWidth + CGFloat(max(0, placement.colSpan - 1)) * spacing
            let h = CGFloat(placement.rowSpan) * rowHeight + CGFloat(max(0, placement.rowSpan - 1)) * spacing
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: max(1, w), height: max(1, h))
            )
        }
    }
}
