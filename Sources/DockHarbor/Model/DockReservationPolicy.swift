import CoreGraphics

/// Parking only works while a visible bar covers the system Dock on its current display.
enum DockReservationPolicy {
    // Conservative threshold for visual coverage, not a documented macOS minimum.
    static let minimumCoveredThickness: CGFloat = 32

    enum Limitation: Equatable {
        case multipleDisplays
        case thinBar
        case hiddenBar
    }

    static func limitation(
        screenMode: ScreenMode, displayCount: Int, thickness: CGFloat,
        barMayHide: Bool
    ) -> Limitation? {
        if barMayHide { return .hiddenBar }
        if screenMode == .menuBarScreen && displayCount > 1 { return .multipleDisplays }
        if thickness < minimumCoveredThickness { return .thinBar }
        return nil
    }
}
