import AppKit
import Foundation
import Testing
@testable import DockHarbor

@Test func elasticColumnTiersCoverAllAppCountsAndNarrowWidths() {
    let cases: [(count: Int, expectedCols: Int)] = [
        (0, 3), (1, 3), (3, 3),
        (4, 4), (12, 4),
        (13, 5), (24, 5),
        (25, 6), (39, 6), (50, 6),
    ]
    for (count, expected) in cases {
        let layout = LauncherGridView.folderPopupLayout(
            appCount: count,
            sourceFrame: NSRect(x: 200, y: 200, width: 88, height: 88),
            containerWidth: 740,
            visibleOriginY: 0,
            visibleHeight: 620)
        #expect(layout.columns == expected, "count=\(count) expected \(expected) columns")
        #expect(layout.rows >= 1)
    }

    // Narrow panel (340pt minimum) clamps 50 apps down to the maximum fitting columns without overflow.
    let narrow = LauncherGridView.folderPopupLayout(
        appCount: 50,
        sourceFrame: NSRect(x: 12, y: 12, width: 88, height: 88),
        containerWidth: 340,
        visibleOriginY: 0,
        visibleHeight: 400)
    #expect(narrow.columns <= 3)
    #expect(narrow.frame.minX >= 12)
    #expect(narrow.frame.maxX <= 340 - 12)
    #expect(narrow.needsScroll)
    #expect(narrow.frame.height <= floor(400 * 0.76))
}

@Test func popupClampsWithinAllFourEdgesAndScrolledViewportWithValidAnchor() {
    let width: CGFloat = 740
    let visibleHeight: CGFloat = 560
    let visibleOriginY: CGFloat = 240

    let corners: [NSRect] = [
        NSRect(x: 12, y: visibleOriginY + 12, width: 88, height: 88),                      // top-left
        NSRect(x: width - 100, y: visibleOriginY + 12, width: 88, height: 88),             // top-right
        NSRect(x: 12, y: visibleOriginY + visibleHeight - 100, width: 182, height: 182),   // bottom-left
        NSRect(x: width - 194, y: visibleOriginY + visibleHeight - 100, width: 182, height: 182), // bottom-right
    ]

    for appCount in [2, 8, 20, 45] {
        for source in corners {
            let layout = LauncherGridView.folderPopupLayout(
                appCount: appCount,
                sourceFrame: source,
                containerWidth: width,
                visibleOriginY: visibleOriginY,
                visibleHeight: visibleHeight)
            #expect(layout.frame.minX >= 12)
            #expect(layout.frame.maxX <= width - 12)
            #expect(layout.frame.minY >= visibleOriginY + 14)
            #expect(layout.frame.maxY <= visibleOriginY + visibleHeight - 14)
            #expect(layout.anchorNormalized.x >= 0 && layout.anchorNormalized.x <= 1)
            #expect(layout.anchorNormalized.y >= 0 && layout.anchorNormalized.y <= 1)
            if layout.needsScroll {
                #expect(layout.frame.height <= floor(visibleHeight * 0.76))
            }
        }
    }
}
