import CoreGraphics

enum LauncherPanelGeometry {
    static func safeArea(visible: CGRect, bar: CGRect, edge: BarEdge, margin: CGFloat, gap: CGFloat) -> CGRect {
        let x0 = visible.minX + min(margin, visible.width / 2)
        let x1 = visible.maxX - min(margin, visible.width / 2)
        let y0 = visible.minY + min(margin, visible.height / 2)
        let y1 = visible.maxY - min(margin, visible.height / 2)
        var left = x0, right = x1, bottom = y0
        switch edge {
        case .bottom: bottom = min(y1, max(y0, bar.maxY + gap))
        case .left: left = min(x1, max(x0, bar.maxX + gap))
        case .right: right = max(x0, min(x1, bar.minX - gap))
        }
        return CGRect(x: left, y: bottom, width: max(0, right - left), height: max(0, y1 - bottom))
    }

    static func frame(safe: CGRect, anchor: CGRect, edge: BarEdge, preferred: CGSize, centered: Bool) -> CGRect {
        let size = CGSize(width: min(max(0, preferred.width), safe.width),
                          height: min(max(0, preferred.height), safe.height))
        let origin: CGPoint
        if centered {
            origin = CGPoint(x: safe.midX - size.width / 2, y: safe.midY - size.height / 2)
        } else {
            origin = switch edge {
            case .bottom: CGPoint(x: anchor.minX, y: safe.minY)
            case .left: CGPoint(x: safe.minX, y: anchor.maxY - size.height)
            case .right: CGPoint(x: safe.maxX - size.width, y: anchor.maxY - size.height)
            }
        }
        return CGRect(x: min(max(origin.x, safe.minX), safe.maxX - size.width),
                      y: min(max(origin.y, safe.minY), safe.maxY - size.height),
                      width: size.width, height: size.height)
    }
}
