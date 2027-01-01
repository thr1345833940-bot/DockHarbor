import CoreGraphics
import Foundation
import Testing
@testable import DockHarbor

@Suite struct WindowClearanceTests {
    private let splits1 = CGRect(x: 2424, y: 0, width: 1146, height: 1440)
    private let splits2 = CGRect(x: 3570, y: 0, width: 1526, height: 1440)
    private let splits3 = CGRect(x: 5096, y: 0, width: 768, height: 1440)

    @Test func maximizedWindowOnSplitsScreenShrinksAboveBottomBarWithoutMovingIntoMenuBar() {
        // Simulates a secondary/Splits screen where visibleFrame reported 0 menuBarInset while
        // the window actually starts at y=25 below the menu bar and extends all the way to 1440.
        let obstacle = DisplayBarObstacle(
            displayID: 21, screenBounds: splits1, menuBarInset: 0, edge: .bottom, thickness: 32)
        let window = CGRect(x: 2424, y: 25, width: 1146, height: 1415)

        let adjusted = WindowClearance.adjustedFrame(
            window: window, obstacle: obstacle, allScreens: [splits1, splits2, splits3], canResize: true)
        #expect(adjusted == CGRect(x: 2424, y: 25, width: 1146, height: 1383))
    }

    @Test func smallerWindowDraggedUnderBottomBarShiftsUpPreservingHeight() {
        let obstacle = DisplayBarObstacle(
            displayID: 22, screenBounds: splits2, menuBarInset: 25, edge: .bottom, thickness: 32)
        let window = CGRect(x: 3700, y: 920, width: 800, height: 520) // maxY = 1440 > 1408

        let adjusted = WindowClearance.adjustedFrame(
            window: window, obstacle: obstacle, allScreens: [splits1, splits2, splits3], canResize: true)
        #expect(adjusted == CGRect(x: 3700, y: 888, width: 800, height: 520))
    }

    @Test func nonResizableWindowShiftsInsteadOfResizing() {
        let obstacle = DisplayBarObstacle(
            displayID: 22, screenBounds: splits2, menuBarInset: 25, edge: .bottom, thickness: 32)
        let window = CGRect(x: 3700, y: 840, width: 500, height: 600)

        let adjusted = WindowClearance.adjustedFrame(
            window: window, obstacle: obstacle, allScreens: [splits1, splits2, splits3], canResize: false)
        #expect(adjusted == CGRect(x: 3700, y: 808, width: 500, height: 600))
    }

    @Test func leftAndRightBarsClampIntrudingWindows() {
        let leftBar = DisplayBarObstacle(
            displayID: 21, screenBounds: splits1, menuBarInset: 25, edge: .left, thickness: 48)
        let leftWindow = CGRect(x: 2424, y: 25, width: 1146, height: 1415)
        let leftAdjusted = WindowClearance.adjustedFrame(
            window: leftWindow, obstacle: leftBar, allScreens: [splits1], canResize: true)
        #expect(leftAdjusted == CGRect(x: 2472, y: 25, width: 1098, height: 1415))

        let rightBar = DisplayBarObstacle(
            displayID: 23, screenBounds: splits3, menuBarInset: 25, edge: .right, thickness: 48)
        let rightWindow = CGRect(x: 5096, y: 25, width: 768, height: 1415)
        let rightAdjusted = WindowClearance.adjustedFrame(
            window: rightWindow, obstacle: rightBar, allScreens: [splits3], canResize: true)
        #expect(rightAdjusted == CGRect(x: 5096, y: 25, width: 720, height: 1415))
    }

    @Test func windowStraddlingStackedDisplaysIsNotClamped() {
        let top = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let bottom = CGRect(x: 0, y: 900, width: 1440, height: 900)
        let obstacle = DisplayBarObstacle(
            displayID: 1, screenBounds: top, menuBarInset: 25, edge: .bottom, thickness: 32)
        // Intentionally spans from top screen down onto bottom screen.
        let straddling = CGRect(x: 200, y: 500, width: 600, height: 600)

        let adjusted = WindowClearance.adjustedFrame(
            window: straddling, obstacle: obstacle, allScreens: [top, bottom], canResize: true)
        #expect(adjusted == nil)

        // Slight overshoot (e.g. 12pt past the bottom of the upper display) is NOT intentional
        // straddling and should still be clamped above the bar.
        let slightOvershoot = CGRect(x: 200, y: 25, width: 600, height: 887) // maxY = 912
        let clamped = WindowClearance.adjustedFrame(
            window: slightOvershoot, obstacle: obstacle, allScreens: [top, bottom], canResize: true)
        #expect(clamped == CGRect(x: 200, y: 25, width: 600, height: 843))
    }

    @Test func clearWindowNeedsNoAdjustment() {
        let obstacle = DisplayBarObstacle(
            displayID: 22, screenBounds: splits2, menuBarInset: 25, edge: .bottom, thickness: 32)
        let clear = CGRect(x: 3570, y: 25, width: 1526, height: 1383)
        #expect(WindowClearance.adjustedFrame(
            window: clear, obstacle: obstacle, allScreens: [splits1, splits2, splits3], canResize: true) == nil)
    }

    @Test func owningDisplayPicksLargestOverlapAcrossSplits() {
        let all = [splits1, splits2, splits3]
        let onMiddle = CGRect(x: 3500, y: 100, width: 900, height: 800)
        #expect(WindowClearance.owningDisplay(for: onMiddle, screens: all) == 1)
    }

    @Test func intrudesSkipsClearAndStraddlingWindows() {
        let obstacle = DisplayBarObstacle(
            displayID: 22, screenBounds: splits2, menuBarInset: 25, edge: .bottom, thickness: 32)
        let clear = CGRect(x: 3570, y: 25, width: 1526, height: 1383)
        let overlapping = CGRect(x: 3570, y: 25, width: 1526, height: 1415)
        #expect(!WindowClearance.intrudes(window: clear, obstacle: obstacle, allScreens: [splits1, splits2, splits3]))
        #expect(WindowClearance.intrudes(window: overlapping, obstacle: obstacle, allScreens: [splits1, splits2, splits3]))
    }

    @Test func intrudingPIDsPrefilterReturnsOnlyOverlappingProcesses() {
        let screens: [(CGDirectDisplayID, CGRect)] = [(21, splits1), (22, splits2), (23, splits3)]
        let obstacles: [CGDirectDisplayID: DisplayBarObstacle] = [
            21: DisplayBarObstacle(displayID: 21, screenBounds: splits1, menuBarInset: 25, edge: .bottom, thickness: 32),
            22: DisplayBarObstacle(displayID: 22, screenBounds: splits2, menuBarInset: 25, edge: .bottom, thickness: 32),
        ]
        let windows: [(pid: pid_t, bounds: CGRect)] = [
            (101, CGRect(x: 2424, y: 25, width: 1146, height: 1383)), // clear on splits1
            (102, CGRect(x: 3570, y: 25, width: 1526, height: 1415)), // overlaps bottom bar on splits2
            (103, CGRect(x: 5096, y: 25, width: 768, height: 1415)),  // splits3 has no obstacle
        ]
        #expect(WindowClearance.intrudingPIDs(windows: windows, obstacles: obstacles, screens: screens) == [102])
    }

    @Test func eligibleSubroleAcceptsStandardAndFramelessMainWindowsButRejectsDialogsAndStrips() {
        #expect(WindowClearance.isEligibleSubrole("AXStandardWindow", size: CGSize(width: 120, height: 80)))
        #expect(WindowClearance.isEligibleSubrole("AXUnknown", size: CGSize(width: 1146, height: 1410)))
        #expect(WindowClearance.isEligibleSubrole(nil, size: CGSize(width: 800, height: 600)))
        #expect(!WindowClearance.isEligibleSubrole("AXUnknown", size: CGSize(width: 1146, height: 32)))
        #expect(!WindowClearance.isEligibleSubrole("AXDialog", size: CGSize(width: 800, height: 600)))
        #expect(!WindowClearance.isEligibleSubrole("AXSystemDialog", size: CGSize(width: 800, height: 600)))
        #expect(!WindowClearance.isEligibleSubrole("AXFloatingWindow", size: CGSize(width: 800, height: 600)))
    }

    @Test func TH11RestoreLease() {
        // 1. Two windows, both suspend paths succeed -> disable once; early return triggers defer -> [disable, enable].
        var log1: [String] = []
        do {
            var lease = EnhancedUISuspension()
            defer { lease.restore { log1.append("enable") } }
            for i in 0..<2 {
                lease.suspendIfNeeded(
                    enabled: { true },
                    disable: { log1.append("disable"); return true })
                #expect(lease.isSuspended)
                if i == 1 { break }
            }
        }
        #expect(log1 == ["disable", "enable"])

        // 2. Never enabled -> empty log.
        var log2: [String] = []
        do {
            var lease = EnhancedUISuspension()
            defer { lease.restore { log2.append("enable") } }
            lease.suspendIfNeeded(
                enabled: { false },
                disable: { log2.append("disable"); return true })
            #expect(!lease.isSuspended)
        }
        #expect(log2.isEmpty)

        // 3. First disable fails, second succeeds -> [attempt, attempt, enable].
        var log3: [String] = []
        var attempts = 0
        do {
            var lease = EnhancedUISuspension()
            defer { lease.restore { log3.append("enable") } }
            for _ in 0..<2 {
                lease.suspendIfNeeded(
                    enabled: { true },
                    disable: {
                        attempts += 1
                        log3.append("attempt")
                        return attempts == 2
                    })
            }
            #expect(lease.isSuspended)
        }
        #expect(log3 == ["attempt", "attempt", "enable"])

        // 4. Consecutive restores do not duplicate enable.
        var enableCount = 0
        var lease4 = EnhancedUISuspension()
        lease4.suspendIfNeeded(enabled: { true }, disable: { true })
        #expect(lease4.isSuspended)
        lease4.restore { enableCount += 1 }
        #expect(!lease4.isSuspended)
        lease4.restore { enableCount += 1 }
        #expect(enableCount == 1)
    }

    @MainActor
    @Test func TH12DragGate() {
        for buttons in [0, 2] {
            var delays: [TimeInterval] = []
            let deferred = WindowClearanceService.deferWhileDragging(buttons: buttons) { delays.append($0) }
            #expect(deferred == false, "buttons=\(buttons)")
            #expect(delays.isEmpty, "buttons=\(buttons)")
        }

        for buttons in [1, 3] {
            var delays: [TimeInterval] = []
            let deferred = WindowClearanceService.deferWhileDragging(buttons: buttons) { delays.append($0) }
            #expect(deferred == true, "buttons=\(buttons)")
            #expect(delays == [0.16], "buttons=\(buttons)")
        }

        var seqDelays: [TimeInterval] = []
        let results = [1, 1, 0].map {
            WindowClearanceService.deferWhileDragging(buttons: $0) { seqDelays.append($0) }
        }
        #expect(results == [true, true, false])
        #expect(seqDelays == [0.16, 0.16])
    }
}
