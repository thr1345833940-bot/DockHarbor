import AppKit

/// Supplies each item's own icon, sized for the bar.
///
/// No recolouring or tinting: we show exactly what the app ships. The work here is entirely about
/// keeping a 1024px `.icns` crisp when drawn at ~24pt.
@MainActor
final class IconService {
    static let shared = IconService()

    private let cache = NSCache<NSString, NSImage>()
    private(set) var revision: UInt64 = 0
    private var stampCache: [String: (stamp: Int, checkedAt: TimeInterval)] = [:]
    private static let stampTTL: TimeInterval = 30

    /// Files the user has dropped into `Icons/`, by override key. Pushed in rather than looked up so
    /// this stays a renderer with no opinion about where the folder is or when it changed.
    private var overrides: [String: URL] = [:]

    init() { cache.countLimit = 512 }

    func setOverrides(_ overrides: [String: URL], forceRefresh: Bool = false) {
        guard forceRefresh || overrides != self.overrides else { return }
        self.overrides = overrides
        // The cache is keyed by the *source* file, so a key that has just gained or lost an override
        // would otherwise keep serving whichever icon it was built with.
        clear()
    }

    /// - Parameter key: what an override file for this cell would be named — see
    ///   `DockItem.iconOverrideKey`. Nil for a cell no file can address.
    func icon(for url: URL, key: String?, pointSize: CGFloat, scale: CGFloat) -> NSImage {
        if let custom = override(for: key, pointSize: pointSize, scale: scale) { return custom }
        let px = pixelSize(pointSize: pointSize, scale: scale)
        // The mtime in the key means an app update invalidates its own entry — no explicit
        // invalidation logic, and no stale icon after an upgrade.
        let key = "\(url.path)|\(px)|\(modificationStamp(of: url))" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let source = NSWorkspace.shared.icon(forFile: url.path)
        let rendered = render(source, pointSize: pointSize, px: px)
        cache.setObject(rendered, forKey: key)
        return rendered
    }

    /// The empty/full pair Finder itself uses. Falls back to SF Symbols if the system resources
    /// ever move.
    func trashIcon(isEmpty: Bool, pointSize: CGFloat, scale: CGFloat) -> NSImage {
        if let custom = override(
            for: IconOverrideService.trashKey, pointSize: pointSize, scale: scale) {
            return custom
        }
        let px = pixelSize(pointSize: pointSize, scale: scale)
        let key = "trash|\(isEmpty)|\(px)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let name = isEmpty ? "TrashIcon" : "FullTrashIcon"
        let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/\(name).icns"
        let source = NSImage(contentsOfFile: path)
            ?? NSImage(systemSymbolName: isEmpty ? "trash" : "trash.fill", accessibilityDescription: "Trash")
            ?? NSImage()
        let rendered = render(source, pointSize: pointSize, px: px)
        cache.setObject(rendered, forKey: key)
        return rendered
    }

    /// What the Trash turns into while a disk is held over it, as in the Dock. Finder's own eject
    /// icon, with the symbol as the fallback.
    func ejectIcon(pointSize: CGFloat, scale: CGFloat) -> NSImage {
        let px = pixelSize(pointSize: pointSize, scale: scale)
        let key = "eject|\(px)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/EjectMediaIcon.icns"
        let source = NSImage(contentsOfFile: path)
            ?? NSImage(systemSymbolName: "eject.fill", accessibilityDescription: "Eject")
            ?? NSImage()
        let rendered = render(source, pointSize: pointSize, px: px)
        cache.setObject(rendered, forKey: key)
        return rendered
    }

    /// The launcher glyph. Unlike everything else in the bar this is our own chrome rather than
    /// somebody's app icon, so it is a template symbol tinted to match the menu bar's text — and
    /// therefore has to be re-rendered when the effective appearance flips.
    func appsMenuIcon(pointSize: CGFloat, scale: CGFloat, appearance: NSAppearance) -> NSImage {
        // A supplied glyph is drawn as supplied — it is a picture the user chose, not chrome of
        // ours, so it keeps its own colours instead of being tinted to the menu bar's text.
        if let custom = override(
            for: IconOverrideService.appsMenuKey, pointSize: pointSize, scale: scale) {
            return custom
        }
        let px = pixelSize(pointSize: pointSize, scale: scale)
        let key = "apps-menu|\(px)|\(appearance.name.rawValue)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let image = NSApplication.shared.applicationIconImage.copy() as? NSImage ?? NSImage()
        image.size = NSSize(width: pointSize, height: pointSize)
        cache.setObject(image, forKey: key)
        return image
    }

    /// A 2×2 frosted mini-drawer previewing up to four hidden running apps at 86% optical scale.
    func overflowIcon(
        urls: [URL], pointSize: CGFloat, scale: CGFloat, appearance: NSAppearance
    ) -> NSImage {
        let previewURLs = Array(urls.prefix(4))
        let px = pixelSize(pointSize: pointSize, scale: scale)
        let signature = previewURLs
            .map { "\($0.path):\(modificationStamp(of: $0, cached: true))" }
            .joined(separator: ",")
        let key = "overflow-drawer|\(px)|\(appearance.name.rawValue)|\(signature)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let icons = previewURLs.map { NSWorkspace.shared.icon(forFile: $0.path) }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return NSImage() }
        rep.size = NSSize(width: pointSize, height: pointSize)

        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let boxSide = (pointSize * 0.86).rounded()
        let boxOrigin = ((pointSize - boxSide) / 2).rounded()
        let boxRect = NSRect(x: boxOrigin, y: boxOrigin, width: boxSide, height: boxSide)
        let cornerRadius = boxSide * 0.24

        let pad = boxSide * 0.12
        let gap = boxSide * 0.06
        let cellSide = (boxSide - pad * 2 - gap) / 2
        let positions = [
            NSPoint(x: boxRect.minX + pad, y: boxRect.maxY - pad - cellSide),
            NSPoint(x: boxRect.minX + pad + cellSide + gap, y: boxRect.maxY - pad - cellSide),
            NSPoint(x: boxRect.minX + pad, y: boxRect.minY + pad),
            NSPoint(x: boxRect.minX + pad + cellSide + gap, y: boxRect.minY + pad),
        ]

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            appearance.performAsCurrentDrawingAppearance {
                let fillPath = NSBezierPath(roundedRect: boxRect, xRadius: cornerRadius, yRadius: cornerRadius)
                let fillColor = isDark
                    ? NSColor.white.withAlphaComponent(0.085)
                    : NSColor.black.withAlphaComponent(0.05)
                fillColor.setFill()
                fillPath.fill()

                for (icon, origin) in zip(icons, positions) {
                    icon.draw(
                        in: NSRect(origin: origin, size: NSSize(width: cellSide, height: cellSide)),
                        from: .zero, operation: .sourceOver, fraction: 0.94)
                }

                let strokeRect = boxRect.insetBy(dx: 0.5, dy: 0.5)
                let strokePath = NSBezierPath(
                    roundedRect: strokeRect,
                    xRadius: max(2, cornerRadius - 0.5),
                    yRadius: max(2, cornerRadius - 0.5))
                let strokeColor = isDark
                    ? NSColor.white.withAlphaComponent(0.20)
                    : NSColor.black.withAlphaComponent(0.14)
                strokeColor.setStroke()
                strokePath.lineWidth = 1
                strokePath.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: pointSize, height: pointSize))
        image.addRepresentation(rep)
        cache.setObject(image, forKey: key)
        return image
    }

    func clear() {
        revision &+= 1
        cache.removeAllObjects()
        stampCache.removeAll()
    }

    func invalidateStamp(for url: URL) {
        revision &+= 1
        stampCache.removeValue(forKey: url.path)
    }

    /// Pre-rasterises application icons off the main thread so opening the launcher desktop for the
    /// first time hits warm memory cache instead of decoding dozens of `.icns` bundles synchronously.
    func preheat(entries: [(url: URL, key: String?)], pointSize: CGFloat, scale: CGFloat) {
        let px = pixelSize(pointSize: pointSize, scale: scale)
        var missing: [(url: URL, cacheKey: String)] = []
        missing.reserveCapacity(entries.count)
        for entry in entries {
            if let key = entry.key, overrides[IconOverrideService.normalise(key)] != nil { continue }
            let stamp = modificationStamp(of: entry.url)
            let cacheKey = "\(entry.url.path)|\(px)|\(stamp)"
            if cache.object(forKey: cacheKey as NSString) == nil {
                missing.append((entry.url, cacheKey))
            }
        }
        guard !missing.isEmpty else { return }

        let generation = revision
        Task.detached(priority: .utility) {
            var rendered: [(String, CGImage)] = []
            rendered.reserveCapacity(missing.count)
            for item in missing {
                if let cgImage = IconService.rasterizeOffMain(url: item.url, px: px) {
                    rendered.append((item.cacheKey, cgImage))
                }
            }
            guard !rendered.isEmpty else { return }
            let size = NSSize(width: pointSize, height: pointSize)
            await MainActor.run {
                let service = IconService.shared
                guard service.revision == generation else { return }
                for (cacheKey, cgImage) in rendered {
                    let key = cacheKey as NSString
                    guard service.cache.object(forKey: key) == nil else { continue }
                    let image = NSImage(cgImage: cgImage, size: size)
                    service.cache.setObject(image, forKey: key)
                }
            }
        }
    }

    nonisolated private static func rasterizeOffMain(url: URL, px: Int) -> CGImage? {
        let source = NSWorkspace.shared.icon(forFile: url.path)
        var proposed = NSRect(x: 0, y: 0, width: px, height: px)
        guard let cgSource = source.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
            return nil
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return cgSource }
        ctx.interpolationQuality = .high
        ctx.draw(cgSource, in: CGRect(x: 0, y: 0, width: px, height: px))
        return ctx.makeImage()
    }

    /// The user's own icon for a cell, rendered exactly like a real one — same cache, same
    /// downscale-never-upscale rule, same mtime in the key so replacing the file takes effect.
    ///
    /// Nil for a file `NSImage` cannot read, which is what makes a stray text file in the folder
    /// harmless rather than a blank cell.
    private func override(for key: String?, pointSize: CGFloat, scale: CGFloat) -> NSImage? {
        guard let key, let url = overrides[IconOverrideService.normalise(key)] else { return nil }
        let px = pixelSize(pointSize: pointSize, scale: scale)
        let cacheKey = "override|\(url.path)|\(px)|\(modificationStamp(of: url, cached: false))" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }

        guard let source = NSImage(contentsOf: url), source.isValid, source.size.width > 0 else {
            return nil
        }
        let rendered = render(source, pointSize: pointSize, px: px)
        cache.setObject(rendered, forKey: cacheKey)
        return rendered
    }

    // MARK: - Rendering

    private func pixelSize(pointSize: CGFloat, scale: CGFloat) -> Int {
        max(1, Int((pointSize * scale).rounded()))
    }

    private func modificationStamp(of url: URL, cached: Bool = true) -> Int {
        let path = url.path
        let now = ProcessInfo.processInfo.systemUptime
        if cached, let entry = stampCache[path], now - entry.checkedAt < Self.stampTTL {
            return entry.stamp
        }
        var info = stat()
        let stamp = stat(path, &info) == 0 ? Int(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int(info.st_mtimespec.tv_nsec) : 0
        if cached { stampCache[path] = (stamp, now) }
        return stamp
    }

    /// Rasterise once, at exactly the pixel size we will draw at, so nothing resamples per frame.
    private func render(_ source: NSImage, pointSize: CGFloat, px: Int) -> NSImage {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return source }

        rep.size = NSSize(width: pointSize, height: pointSize)

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            let rect = NSRect(x: 0, y: 0, width: pointSize, height: pointSize)
            if let best = bestRepresentation(of: source, forPixelSize: px) {
                best.draw(in: rect)
            } else {
                source.draw(in: rect)
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: pointSize, height: pointSize))
        image.addRepresentation(rep)
        return image
    }

    /// Smallest representation at or above the target, so we always downscale.
    ///
    /// Upscaling the 32px representation is the classic blurry-dock-icon bug. Returns nil when the
    /// image does not expose usable representations (some system icons are drawn dynamically), in
    /// which case AppKit picks for itself against our high-resolution context.
    private func bestRepresentation(of image: NSImage, forPixelSize px: Int) -> NSImageRep? {
        let usable = image.representations.filter { $0.pixelsWide > 0 && $0.pixelsHigh > 0 }
        guard usable.count > 1 else { return nil }
        let atOrAbove = usable.filter { $0.pixelsWide >= px }.min { $0.pixelsWide < $1.pixelsWide }
        return atOrAbove ?? usable.max { $0.pixelsWide < $1.pixelsWide }
    }
}
