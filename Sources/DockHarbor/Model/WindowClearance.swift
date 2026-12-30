import CoreGraphics

/// Describes a visible, non-auto-hidden bar on one display in CoreGraphics global coordinates
/// (top-left origin, +Y downward — matching `AXPosition`/`AXSize` and `CGDisplayBounds`).
struct DisplayBarObstacle: Equatable, Sendable {
    var displayID: CGDirectDisplayID
    var screenBounds: CGRect
    var menuBarInset: CGFloat
    var edge: BarEdge
    var thickness: CGFloat

    /// The screen strip occupied by the bar.
    var barRect: CGRect {
        switch edge {
        case .bottom:
            CGRect(
                x: screenBounds.minX,
                y: screenBounds.maxY - thickness,
                width: screenBounds.width,
                height: thickness)
        case .left:
            CGRect(
                x: screenBounds.minX,
                y: screenBounds.minY + menuBarInset,
                width: thickness,
                height: max(1, screenBounds.height - menuBarInset))
        case .right:
            CGRect(
                x: screenBounds.maxX - thickness,
                y: screenBounds.minY + menuBarInset,
                width: thickness,
                height: max(1, screenBounds.height - menuBarInset))
        }
    }

    /// The usable work area on this display, clear of both the menu bar and DockHarbor's bar.
    var workArea: CGRect {
        let top = screenBounds.minY + menuBarInset
        switch edge {
        case .bottom:
            return CGRect(
                x: screenBounds.minX,
                y: top,
                width: screenBounds.width,
                height: max(1, screenBounds.maxY - top - thickness))
        case .left:
            return CGRect(
                x: screenBounds.minX + thickness,
                y: top,
                width: max(1, screenBounds.width - thickness),
                height: max(1, screenBounds.maxY - top))
        case .right:
            return CGRect(
                x: screenBounds.minX,
                y: top,
                width: max(1, screenBounds.width - thickness),
                height: max(1, screenBounds.maxY - top))
        }
    }
}

/// Pure geometry solver that keeps ordinary application windows from intruding under visible bars
/// across any number of physical or Splits virtual displays.
enum WindowClearance {
    /// Tolerance in points so rounding differences never cause repeated adjustments.
    static let tolerance: CGFloat = 1.0
    /// Windows whose leading edge is within this margin of the opposite screen boundary are treated
    /// as maximized / edge-tiled and resized in place rather than shifted off the top/opposite edge.
    private static let edgeSnapMargin: CGFloat = 8.0

    /// Accepts standard windows and frameless/custom main windows that report an empty or unknown
    /// AX subrole (common in some Electron, Chromium, and SwiftUI apps), while excluding dialogs,
    /// sheets, popovers, floating palettes, and tiny utility strips.
    static func isEligibleSubrole(_ subrole: String?, size: CGSize) -> Bool {
        switch subrole {
        case "AXStandardWindow":
            return true
        case nil, "", "AXUnknown":
            return size.width >= 200 && size.height >= 120
        default:
            return false
        }
    }

    /// Picks the display that owns `window` by largest intersection area (falling back to center).
    static func owningDisplay(for window: CGRect, screens: [CGRect]) -> Int? {
        var bestIndex: Int?
        var bestArea: CGFloat = 0
        for (index, screen) in screens.enumerated() {
            let intersection = window.intersection(screen)
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }
        if let bestIndex { return bestIndex }
        let center = CGPoint(x: window.midX, y: window.midY)
        return screens.firstIndex { $0.contains(center) }
    }

    /// Cheap geometric intrusion check so callers can skip `isSettable` / adjustment AX queries
    /// for windows that are already clear of the bar.
    static func intrudes(
        window: CGRect,
        obstacle: DisplayBarObstacle,
        allScreens: [CGRect]
    ) -> Bool {
        guard window.width > 1, window.height > 1 else { return false }
        let overlap = window.intersection(obstacle.barRect)
        guard !overlap.isNull, overlap.width > tolerance, overlap.height > tolerance else {
            return false
        }
        return !straddlesAdjacentDisplay(window: window, obstacle: obstacle, allScreens: allScreens)
    }

    /// Filters a list of `(pid, bounds)` entries (typically from `CGWindowListCopyWindowInfo`) to
    /// only the PIDs that have at least one window geometrically intruding into a visible bar.
    static func intrudingPIDs(
        windows: [(pid: pid_t, bounds: CGRect)],
        obstacles: [CGDirectDisplayID: DisplayBarObstacle],
        screens: [(CGDirectDisplayID, CGRect)]
    ) -> Set<pid_t> {
        guard !obstacles.isEmpty, !screens.isEmpty else { return [] }
        let allBounds = screens.map(\.1)
        var result: Set<pid_t> = []
        for entry in windows {
            guard !result.contains(entry.pid),
                  let ownerIndex = owningDisplay(for: entry.bounds, screens: allBounds) else {
                continue
            }
            let displayID = screens[ownerIndex].0
            guard let obstacle = obstacles[displayID] else { continue }
            if intrudes(window: entry.bounds, obstacle: obstacle, allScreens: allBounds) {
                result.insert(entry.pid)
            }
        }
        return result
    }

    /// Computes an adjusted CG-coordinate frame for `window` if it intrudes into `obstacle.barRect`,
    /// or returns `nil` when no change is needed (including when the window legitimately straddles
    /// an adjacent display past the bar edge).
    static func adjustedFrame(
        window: CGRect,
        obstacle: DisplayBarObstacle,
        allScreens: [CGRect],
        canResize: Bool
    ) -> CGRect? {
        guard window.width > 1, window.height > 1 else { return nil }
        let bar = obstacle.barRect
        let overlap = window.intersection(bar)
        guard !overlap.isNull, overlap.width > tolerance, overlap.height > tolerance else {
            return nil
        }

        // Do not clamp a window intentionally straddling onto another display beyond the bar edge.
        if straddlesAdjacentDisplay(window: window, obstacle: obstacle, allScreens: allScreens) {
            return nil
        }

        let work = obstacle.workArea
        var result = window

        switch obstacle.edge {
        case .bottom:
            guard window.maxY > work.maxY + tolerance else { return nil }
            // Treat windows starting near the top of the display (including under a standard or
            // notch menu bar, even when `visibleFrame` reports 0 inset on a secondary screen) as
            // top-anchored so we shrink height instead of pushing them up into the menu bar.
            let topAnchorZone = obstacle.screenBounds.minY + max(obstacle.menuBarInset, 38) + edgeSnapMargin
            if canResize {
                if window.minY <= topAnchorZone || window.height > work.height {
                    result.origin.y = max(window.minY, work.minY)
                    result.size.height = max(1, work.maxY - result.origin.y)
                } else {
                    result.origin.y = max(work.minY, work.maxY - window.height)
                    if result.maxY > work.maxY {
                        result.size.height = max(1, work.maxY - result.origin.y)
                    }
                }
            } else {
                result.origin.y = max(work.minY, work.maxY - window.height)
            }

        case .left:
            guard window.minX < work.minX - tolerance else { return nil }
            if canResize {
                if window.maxX >= work.maxX - edgeSnapMargin || window.width > work.width {
                    let right = min(window.maxX, work.maxX)
                    result.origin.x = work.minX
                    result.size.width = max(1, right - work.minX)
                } else {
                    result.origin.x = work.minX
                    if result.maxX > work.maxX {
                        result.size.width = max(1, work.maxX - result.origin.x)
                    }
                }
            } else {
                result.origin.x = work.minX
            }

        case .right:
            guard window.maxX > work.maxX + tolerance else { return nil }
            if canResize {
                if window.minX <= work.minX + edgeSnapMargin || window.width > work.width {
                    result.origin.x = max(window.minX, work.minX)
                    result.size.width = max(1, work.maxX - result.origin.x)
                } else {
                    result.origin.x = max(work.minX, work.maxX - window.width)
                    if result.maxX > work.maxX {
                        result.size.width = max(1, work.maxX - result.origin.x)
                    }
                }
            } else {
                result.origin.x = max(work.minX, work.maxX - window.width)
            }
        }

        let changed = abs(result.origin.x - window.origin.x) > tolerance
            || abs(result.origin.y - window.origin.y) > tolerance
            || abs(result.size.width - window.size.width) > tolerance
            || abs(result.size.height - window.size.height) > tolerance
        return changed ? result.integral : nil
    }

    private static func straddlesAdjacentDisplay(
        window: CGRect, obstacle: DisplayBarObstacle, allScreens: [CGRect]
    ) -> Bool {
        // Require substantial spillover onto an adjacent display before treating the window as
        // intentionally straddling; a slight overshoot (e.g. dragged a few points past the bottom
        // of an upper monitor) should still be clamped clear of the bar.
        let straddleThreshold = max(obstacle.thickness, 48)
        let spill: CGRect
        switch obstacle.edge {
        case .bottom:
            guard window.maxY > obstacle.screenBounds.maxY + straddleThreshold else { return false }
            spill = CGRect(
                x: window.minX, y: obstacle.screenBounds.maxY,
                width: window.width, height: window.maxY - obstacle.screenBounds.maxY)
        case .left:
            guard window.minX < obstacle.screenBounds.minX - straddleThreshold else { return false }
            spill = CGRect(
                x: window.minX, y: window.minY,
                width: obstacle.screenBounds.minX - window.minX, height: window.height)
        case .right:
            guard window.maxX > obstacle.screenBounds.maxX + straddleThreshold else { return false }
            spill = CGRect(
                x: obstacle.screenBounds.maxX, y: window.minY,
                width: window.maxX - obstacle.screenBounds.maxX, height: window.height)
        }
        return allScreens.contains { screen in
            screen != obstacle.screenBounds && !screen.intersection(spill).isNull
                && !screen.intersection(spill).isEmpty
        }
    }
}
