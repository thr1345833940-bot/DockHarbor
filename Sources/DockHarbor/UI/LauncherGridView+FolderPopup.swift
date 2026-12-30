import AppKit
import QuartzCore

extension LauncherGridView {
    /// Computes Samsung One UI–style in-place pop-up folder geometry:
    /// - Elastic columns by app count: 0–3 → 3, 4–12 → 4, 13–24 → 5, 25+ → 6 (clamped to panel width).
    /// - Compact height with no artificial 160pt floor, capped at 76% of the visible viewport height
    ///   (falling back to an internal vertical scroll view for large folders).
    /// - Centered over `sourceFrame` and clamped cleanly inside the visible viewport margins.
    nonisolated static func folderPopupLayout(
        appCount: Int,
        sourceFrame: NSRect?,
        containerWidth: CGFloat,
        visibleOriginY: CGFloat,
        visibleHeight: CGFloat,
        pitch: CGFloat = 94,
        spacing: CGFloat = 6
    ) -> FolderPopupLayout {
        let outerMarginX: CGFloat = 12
        let outerMarginY: CGFloat = 14
        let padX: CGFloat = 12
        let padTop: CGFloat = 6
        let padBottom: CGFloat = 12
        let headerHeight = Self.popupHeaderHeight

        let desiredColumns: Int = switch appCount {
        case ...3: 3
        case 4...12: 4
        case 13...24: 5
        default: 6
        }

        let maxWidth = max(180, containerWidth - outerMarginX * 2)
        let maxFittingColumns = max(1, Int((maxWidth - padX * 2 + spacing) / pitch))
        let columns = min(desiredColumns, maxFittingColumns)
        let cellPitch = min(pitch, max(60, (maxWidth - padX * 2 + spacing) / CGFloat(columns)))
        let folderWidth = min(maxWidth, CGFloat(columns) * cellPitch - spacing + padX * 2)

        let rows = max(1, Int(ceil(Double(max(1, appCount)) / Double(columns))))
        let contentHeight = padTop + CGFloat(rows) * cellPitch - spacing + padBottom
        let naturalHeight = headerHeight + contentHeight

        let safeVisibleHeight = max(headerHeight + 60, visibleHeight - outerMarginY * 2)
        let maxPopupHeight = max(headerHeight + 60, min(floor(visibleHeight * 0.76), safeVisibleHeight))
        let needsScroll = naturalHeight > maxPopupHeight + 0.5
        let folderHeight = needsScroll ? maxPopupHeight : naturalHeight
        let viewportHeight = max(1, folderHeight - headerHeight)

        let sourceCenter = sourceFrame.map { NSPoint(x: $0.midX, y: $0.midY) }
            ?? NSPoint(x: containerWidth / 2, y: visibleOriginY + visibleHeight / 2)
        let minX = outerMarginX
        let maxX = max(outerMarginX, containerWidth - folderWidth - outerMarginX)
        let clampedX = min(maxX, max(minX, sourceCenter.x - folderWidth / 2)).rounded()

        let minY = max(outerMarginY, visibleOriginY + outerMarginY)
        let maxY = max(minY, visibleOriginY + visibleHeight - folderHeight - outerMarginY)
        let clampedY = min(maxY, max(minY, sourceCenter.y - folderHeight / 2)).rounded()

        let frame = NSRect(
            x: clampedX,
            y: clampedY,
            width: folderWidth.rounded(),
            height: folderHeight.rounded())
        let anchorX = min(1, max(0, (sourceCenter.x - frame.minX) / max(1, frame.width)))
        let anchorY = min(1, max(0, (sourceCenter.y - frame.minY) / max(1, frame.height)))

        return FolderPopupLayout(
            columns: columns,
            rows: rows,
            cellPitch: cellPitch,
            headerHeight: headerHeight,
            contentHeight: contentHeight,
            viewportHeight: viewportHeight,
            frame: frame,
            needsScroll: needsScroll,
            anchorNormalized: CGPoint(x: anchorX, y: anchorY))
    }

    func syncFolderOverlay(
        openedFolder: LauncherFolder?,
        width: CGFloat,
        minimumHeight: CGFloat,
        rootHeight: CGFloat,
        visibleOriginY: CGFloat,
        catalogChanged: Bool,
        isFreshFolderOpen: Bool,
        rect: (LauncherGridPlacement, NSPoint, CGFloat) -> NSRect
    ) {
        if let folder = openedFolder {
            let sourceFrame = rootTargets.first(where: { $0.id == folder.id })?.frame
            let popup = Self.folderPopupLayout(
                appCount: folder.apps.count,
                sourceFrame: sourceFrame,
                containerWidth: width,
                visibleOriginY: visibleOriginY,
                visibleHeight: minimumHeight,
                pitch: pitch,
                spacing: spacing)
            folderArea = popup.frame
            // Keep the outer desktop height unchanged: oversized folders scroll internally instead
            // of stretching the main desktop canvas.
            let totalHeight = max(minimumHeight, rootHeight)

            let reuseFolder = !catalogChanged
                && cachedFolderOverlay?.id == folder.id
                && cachedFolderOverlay?.folder == folder
                && abs((cachedFolderOverlay?.width ?? -1) - width) < 0.5
                && abs((cachedFolderOverlay?.minimumHeight ?? -1) - minimumHeight) < 0.5
                && abs((cachedFolderOverlay?.visibleOriginY ?? -1) - visibleOriginY) < 0.5
                && cachedFolderOverlay?.sourceFrame == sourceFrame
                && folderForeground?.superview === self

            if !reuseFolder {
                if cachedFolderOverlay?.id == folder.id, let existingScroll = folderScrollView {
                    savedFolderScrollOriginY = existingScroll.contentView.bounds.origin.y
                } else if cachedFolderOverlay?.id != folder.id {
                    savedFolderScrollOriginY = 0
                }

                folderForeground?.removeFromSuperview()
                targets = []
                folderItemViews = [:]
                folderScrollView = nil
                folderDocumentView = nil

                let foreground = LauncherGridContainer(frame: NSRect(x: 0, y: 0, width: width, height: totalHeight))
                if let bg = rootBackground {
                    addSubview(foreground, positioned: .above, relativeTo: bg)
                } else {
                    addSubview(foreground)
                }
                folderForeground = foreground

                // Outer shadow host (`masksToBounds = false`) keeps the drop shadow unclipped while
                // the inner visual-effect card clips its rounded corners cleanly.
                let shadowHost = LauncherFlippedView(frame: folderArea)
                shadowHost.wantsLayer = true
                shadowHost.layer?.masksToBounds = false
                shadowHost.layer?.shadowColor = NSColor.black.cgColor
                shadowHost.layer?.shadowOpacity = 0.34
                shadowHost.layer?.shadowRadius = 20
                shadowHost.layer?.shadowOffset = CGSize(width: 0, height: 6)
                shadowHost.layer?.shadowPath = CGPath(
                    roundedRect: shadowHost.bounds, cornerWidth: 18, cornerHeight: 18, transform: nil)
                foreground.addSubview(shadowHost)

                let card = NSVisualEffectView(frame: shadowHost.bounds)
                card.material = .popover
                card.blendingMode = .withinWindow
                card.state = .active
                card.wantsLayer = true
                card.layer?.cornerRadius = 18
                card.layer?.masksToBounds = true
                card.layer?.borderWidth = 1
                shadowHost.addSubview(card)

                let tintOverlay = NSView(frame: card.bounds)
                tintOverlay.wantsLayer = true
                card.addSubview(tintOverlay)

                effectiveAppearance.performAsCurrentDrawingAppearance {
                    card.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
                    tintOverlay.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.55).cgColor
                }

                let popupContent = LauncherFlippedView(frame: card.bounds)
                card.addSubview(popupContent)

                // Embedded header: clickable folder title (triggers rename) + lightweight close button.
                let titleButton = LauncherActionButton(frame: NSRect(
                    x: 14, y: 5, width: max(40, folderArea.width - 52), height: popup.headerHeight - 10))
                titleButton.title = folder.title
                titleButton.alignment = .left
                titleButton.font = .systemFont(ofSize: 14, weight: .semibold)
                titleButton.contentTintColor = .labelColor
                titleButton.cell?.lineBreakMode = .byTruncatingTail
                titleButton.isBordered = false
                titleButton.refusesFirstResponder = true
                titleButton.toolTip = String(localized: "Rename Folder")
                titleButton.setAccessibilityLabel(folder.title)
                titleButton.onPress = { [weak self] in self?.onRenameFolder?(folder) }
                popupContent.addSubview(titleButton)

                let closeButton = LauncherActionButton(frame: NSRect(
                    x: folderArea.width - 34, y: 6, width: 26, height: 26))
                closeButton.image = NSImage(
                    systemSymbolName: "xmark.circle.fill",
                    accessibilityDescription: String(localized: "Close"))?
                    .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
                closeButton.imagePosition = .imageOnly
                closeButton.isBordered = false
                closeButton.contentTintColor = .secondaryLabelColor
                closeButton.refusesFirstResponder = true
                closeButton.toolTip = String(localized: "Close")
                closeButton.setAccessibilityLabel(String(localized: "Close"))
                closeButton.onPress = { [weak self] in self?.onCloseFolder?() }
                popupContent.addSubview(closeButton)

                let divider = NSView(frame: NSRect(
                    x: 12, y: popup.headerHeight - 1, width: max(0, folderArea.width - 24), height: 1))
                divider.wantsLayer = true
                divider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
                popupContent.addSubview(divider)

                // Independent vertical scroll view for folder icons (no horizontal scroll).
                let scrollFrame = NSRect(
                    x: 0, y: popup.headerHeight, width: folderArea.width, height: popup.viewportHeight)
                let scroll = LauncherFolderScrollView(frame: scrollFrame)
                scroll.drawsBackground = false
                scroll.hasVerticalScroller = popup.needsScroll
                scroll.hasHorizontalScroller = false
                scroll.autohidesScrollers = true
                scroll.scrollerStyle = .overlay
                scroll.borderType = .noBorder
                scroll.automaticallyAdjustsContentInsets = false
                scroll.contentInsets = NSEdgeInsetsZero

                let docHeight = max(popup.viewportHeight, popup.contentHeight)
                let docView = LauncherFlippedView(frame: NSRect(x: 0, y: 0, width: folderArea.width, height: docHeight))
                scroll.documentView = docView
                popupContent.addSubview(scroll)
                folderScrollView = scroll
                folderDocumentView = docView

                if folder.apps.isEmpty {
                    let placeholderSide: CGFloat = 48
                    let emptyView = NSImageView(frame: NSRect(
                        x: (folderArea.width - placeholderSide) / 2,
                        y: (docHeight - placeholderSide) / 2,
                        width: placeholderSide,
                        height: placeholderSide))
                    emptyView.image = emptyFolderIcon(size: placeholderSide)
                    emptyView.alphaValue = 0.55
                    docView.addSubview(emptyView)
                } else {
                    let placements = LauncherGridLayout.place(
                        folder.apps.map(LauncherItem.app), columns: popup.columns)
                    let contentSpanWidth = CGFloat(popup.columns) * popup.cellPitch - spacing
                    let origin = NSPoint(
                        x: max(12, ((folderArea.width - contentSpanWidth) / 2).rounded()),
                        y: 6)
                    for placement in placements {
                        guard let app = folder.apps.first(where: { $0.id == placement.id }) else { continue }
                        let tileFrame = rect(placement, origin, popup.cellPitch)
                        targets.append(Target(id: app.id, frame: tileFrame))
                        let tile = appTile(app, frame: tileFrame)
                        folderItemViews[app.id] = tile
                        docView.addSubview(tile)
                    }
                }

                let maxScrollY = max(0, docHeight - popup.viewportHeight)
                let restoredY = min(maxScrollY, max(0, savedFolderScrollOriginY))
                if restoredY > 0 {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: restoredY))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }

                cachedFolderOverlay = (folder.id, folder, width, minimumHeight, visibleOriginY, sourceFrame)

                if isFreshFolderOpen {
                    lastAnimatedFolderID = folder.id
                    if let bg = rootBackground {
                        bg.alphaValue = 1
                        NSAnimationContext.runAnimationGroup { context in
                            context.duration = Self.popupOpenDuration
                            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                            bg.animator().alphaValue = Self.dimmedRootAlpha
                        }
                    }
                    if let layer = shadowHost.layer {
                        let ax = popup.anchorNormalized.x * shadowHost.bounds.width
                        let ay = popup.anchorNormalized.y * shadowHost.bounds.height
                        var startTransform = CATransform3DIdentity
                        startTransform = CATransform3DTranslate(startTransform, ax, ay, 0)
                        startTransform = CATransform3DScale(startTransform, 0.86, 0.86, 1)
                        startTransform = CATransform3DTranslate(startTransform, -ax, -ay, 0)

                        let scaleAnim = CABasicAnimation(keyPath: "transform")
                        scaleAnim.fromValue = NSValue(caTransform3D: startTransform)
                        scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                        scaleAnim.duration = Self.popupOpenDuration
                        scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

                        let opacityAnim = CABasicAnimation(keyPath: "opacity")
                        opacityAnim.fromValue = 0.0
                        opacityAnim.toValue = 1.0
                        opacityAnim.duration = Self.popupOpenDuration
                        opacityAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

                        layer.add(scaleAnim, forKey: "popupScale")
                        layer.add(opacityAnim, forKey: "popupOpacity")
                    }
                }
            } else {
                folderForeground?.frame = NSRect(x: 0, y: 0, width: width, height: totalHeight)
            }
            let targetSize = NSSize(width: width, height: totalHeight)
            if frame.size != targetSize { setFrameSize(targetSize) }
        } else {
            folderForeground?.removeFromSuperview()
            folderForeground = nil
            folderScrollView = nil
            folderDocumentView = nil
            folderItemViews = [:]
            cachedFolderOverlay = nil
            lastAnimatedFolderID = nil
            savedFolderScrollOriginY = 0
            rootBackground?.removeFromSuperview()
            rootBackground = nil
            folderArea = .zero
            targets = rootTargets
            let targetSize = NSSize(width: width, height: max(minimumHeight, rootHeight))
            if frame.size != targetSize { setFrameSize(targetSize) }
        }
    }
}
