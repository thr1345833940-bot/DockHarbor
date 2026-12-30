import AppKit
import Testing
@testable import DockHarbor

@Test func launcherFitsAboveBottomBarEvenWhenRememberedHeightIsTooLarge() {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 500)
    let bar = CGRect(x: 0, y: 0, width: 1000, height: 82)
    let safe = LauncherPanelGeometry.safeArea(visible: screen, bar: bar, edge: .bottom, margin: 8, gap: 6)
    let frame = LauncherPanelGeometry.frame(safe: safe, anchor: CGRect(x: 10, y: 0, width: 30, height: 30),
        edge: .bottom, preferred: CGSize(width: 740, height: 700), centered: false)
    #expect(frame.minY == 88)
    #expect(frame.maxY == 492)
    #expect(!frame.intersects(bar))
}

@Test func launcherSideBarsAndCenteredLayoutUseSafeAreaOnOffsetDisplays() {
    let screen = CGRect(x: -900, y: 50, width: 900, height: 440)
    for edge in [BarEdge.left, .right] {
        let bar = CGRect(x: edge == .left ? screen.minX : screen.maxX - 70, y: screen.minY, width: 70, height: screen.height)
        let safe = LauncherPanelGeometry.safeArea(visible: screen, bar: bar, edge: edge, margin: 8, gap: 6)
        for centered in [false, true] {
            let frame = LauncherPanelGeometry.frame(safe: safe, anchor: bar, edge: edge,
                preferred: CGSize(width: 1500, height: 800), centered: centered)
            #expect(safe.contains(frame))
            #expect(!frame.intersects(bar))
            if centered { #expect(frame.midX == safe.midX && frame.midY == safe.midY) }
        }
    }
}

@Test func centeredLauncherStaysAboveBottomBarOnVeryShortScreen() {
    let screen = CGRect(x: 0, y: 0, width: 500, height: 180)
    let bar = CGRect(x: 0, y: 0, width: 500, height: 80)
    let safe = LauncherPanelGeometry.safeArea(visible: screen, bar: bar, edge: .bottom, margin: 8, gap: 6)
    let frame = LauncherPanelGeometry.frame(safe: safe, anchor: bar, edge: .bottom,
        preferred: CGSize(width: 340, height: 300), centered: true)
    #expect(frame.height == 86)
    #expect(frame.midY == safe.midY)
    #expect(!frame.intersects(bar))
}

@MainActor
@Test func barLevelIsElevatedOnlyForActualParkedDockAndDropsToFloatingInFullScreen() {
    #expect(BarPanel.level(coveringParkedDock: false) == .floating)
    #expect(BarPanel.level(coveringParkedDock: true).rawValue > Int(CGWindowLevelForKey(.dockWindow)))
    #expect(BarPanel.level(coveringParkedDock: true, isFullScreen: true) == .floating)
    #expect(BarPanel.level(coveringParkedDock: false, isFullScreen: true) == .floating)
}
