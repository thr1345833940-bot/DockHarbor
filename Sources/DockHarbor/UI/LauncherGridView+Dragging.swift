import AppKit
import QuartzCore

extension LauncherGridView {
    /// Center 50% × 50% merge hitbox inside a target tile, cleanly separating intentional folder
    /// creation / merge from outer edge push-away zones.
    nonisolated static func mergeZoneRect(for frame: NSRect) -> NSRect {
        frame.insetBy(dx: frame.width * 0.25, dy: frame.height * 0.25)
    }

    func start(_ id: UUID, event: NSEvent) {
        guard allowsReordering else { return }
        landingGhost?.removeFromSuperview()
        landingGhost = nil
        dragStart = convert(event.locationInWindow, from: nil)
        dragGrabOffset = nil
        if folderID == nil, let placement = currentRootPlacement(for: id) {
            let frame = rootRect(for: placement)
            dragGrabOffset = NSPoint(x: dragStart.x - frame.minX, y: dragStart.y - frame.minY)
        }
        hoverID = nil
        mergeArmed = false
        outsideArmed = false
    }


    private func isRootApp(_ id: UUID) -> Bool {
        items.contains {
            if case .app(let app) = $0 { return app.id == id }
            return false
        }
    }

    private func isRootFolder(_ id: UUID) -> Bool {
        items.contains {
            if case .folder(let folder) = $0 { return folder.id == id }
            return false
        }
    }

    private func rootRect(for placement: LauncherGridPlacement) -> NSRect {
        let (_, cell, left) = rootGridMetrics
        return NSRect(
            x: left + CGFloat(placement.column) * cell,
            y: 12 + CGFloat(placement.row) * cell,
            width: CGFloat(placement.width) * cell - spacing,
            height: CGFloat(placement.height) * cell - spacing)
    }

    private func targetGridPoint(forSpan span: (columns: Int, rows: Int), at point: NSPoint) -> LauncherGridPoint {
        let (columns, cell, left) = rootGridMetrics
        guard cell > 0 else { return LauncherGridPoint(column: 0, row: 0) }
        let w = min(columns, max(1, span.columns))
        let h = max(1, span.rows)
        let offset = dragGrabOffset ?? NSPoint(x: CGFloat(w) * cell / 2, y: CGFloat(h) * cell / 2)
        let col = max(0, min(columns - w, Int(round((point.x - left - offset.x) / cell))))
        let row = min(LauncherGridPoint.maximumRows - h,
                      max(0, Int(round((point.y - 12 - offset.y) / cell))))
        return LauncherGridPoint(column: col, row: row)
    }

    private func rootSpan(for id: UUID) -> (columns: Int, rows: Int) {
        items.first(where: { $0.id == id })?.span ?? (1, 1)
    }

    private func currentRootPlacement(for id: UUID) -> LauncherGridPlacement? {
        cachedRootLayout?.placements.first(where: { $0.id == id })
    }

    /// Resolves a drag point to a target slot, bridging the `spacing` gaps between tiles and
    /// snapping row margins / trailing space so drops never fail merely from landing in a gap.
    /// Returns `nil` when pointing directly at the dragged item's own slot (no-op).
    static func resolveDropTarget(
        at point: NSPoint,
        in choices: [Target],
        excluding draggedID: UUID,
        spacing: CGFloat
    ) -> (target: Target, after: Bool, directHit: Bool)? {
        let pad = spacing / 2 + 1
        // Direct hit on any tile including half the surrounding gap.
        if let hit = choices.first(where: { $0.frame.insetBy(dx: -pad, dy: -pad).contains(point) }) {
            guard hit.id != draggedID else { return nil }
            return (hit, point.x > hit.frame.midX, hit.frame.contains(point))
        }
        let others = choices.filter { $0.id != draggedID }
        guard !others.isEmpty else { return nil }
        // Prefer tiles on the same visual row band as `point`.
        let sameRow = others.filter { point.y >= $0.frame.minY - pad && point.y <= $0.frame.maxY + pad }
        if !sameRow.isEmpty {
            if let nearest = sameRow.min(by: { abs($0.frame.midX - point.x) < abs($1.frame.midX - point.x) }) {
                return (nearest, point.x > nearest.frame.midX, false)
            }
        }
        // Below the last row: append after the final tile. Above the first row: prepend before first.
        if let maxY = others.map(\.frame.maxY).max(), point.y > maxY, let last = others.last {
            return (last, true, false)
        }
        if let minY = others.map(\.frame.minY).min(), point.y < minY, let first = others.first {
            return (first, false, false)
        }
        if let nearest = others.min(by: {
            hypot($0.frame.midX - point.x, $0.frame.midY - point.y)
                < hypot($1.frame.midX - point.x, $1.frame.midY - point.y)
        }) {
            return (nearest, point.x > nearest.frame.midX, false)
        }
        return nil
    }

    func drag(_ id: UUID, event: NSEvent) {
        guard allowsReordering else { return }
        let point = convert(event.locationInWindow, from: nil)
        if draggedID == nil {
            guard hypot(point.x - dragStart.x, point.y - dragStart.y) > 6 else { return }
            dragSessionID &+= 1
            draggedID = id
            dragStartHeight = frame.height
            dragStartBackgroundHeight = rootBackground?.frame.height
            dragStartPlacements = cachedRootLayout?.placements ?? []
            previewPlacements = dragStartPlacements
            pendingReflowTarget = nil
            onDragging?(true)
            if folderID == nil, let tile = rootTileViews[id] {
                hiddenDraggedTile = tile
                hiddenDraggedTileAlpha = tile.alphaValue
                // Use alphaValue = 0 instead of isHidden = true: hiding the tracking view (or its
                // ancestor) causes AppKit to immediately abort mouseDragged/mouseUp delivery.
                tile.alphaValue = 0
            } else if folderID != nil, let tile = folderItemViews[id] {
                hiddenDraggedTile = tile
                hiddenDraggedTileAlpha = tile.alphaValue
                tile.alphaValue = 0
            }
            // Slightly enlarged (1.06×) ghost with soft drop shadow following the pointer.
            let ghostSide: CGFloat = (56 * 1.06).rounded()
            let ghost = LauncherDragGhost(frame: NSRect(
                x: point.x - ghostSide / 2,
                y: point.y - ghostSide / 2,
                width: ghostSide,
                height: ghostSide))
            ghost.image = dragGhostImage(for: id)
            ghost.imageScaling = .scaleProportionallyUpOrDown
            ghost.wantsLayer = true
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
            ghost.shadow = shadow
            ghost.alphaValue = 0.94
            addSubview(ghost)
            self.ghost = ghost

            let indicator = NSView()
            indicator.wantsLayer = true
            indicator.isHidden = true
            addSubview(indicator, positioned: .below, relativeTo: ghost)
            self.indicator = indicator
        }
        lastDragPoint = point
        if let ghost {
            ghost.frame.origin = NSPoint(x: point.x - ghost.frame.width / 2, y: point.y - ghost.frame.height / 2)
        }
        let rawOutside = folderID != nil && !folderArea.contains(point)
        if rawOutside && !outsideArmed && outsideWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.draggedID == id else { return }
                self.outsideArmed = true
                self.rootBackground?.alphaValue = 1
                self.folderForeground?.alphaValue = 0
                self.outsideWork = nil
                self.updateDragTarget(id: id, point: self.lastDragPoint)
            }
            outsideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        } else if !rawOutside && !outsideArmed {
            // Only cancel arming if the user moved back in before the 280ms commit threshold.
            // Once armed (`outsideArmed == true`), stay latched in desktop drop mode so the
            // expanded folder never pops back up while aiming beside the folder.
            outsideWork?.cancel()
            outsideWork = nil
        }
        updateDragTarget(id: id, point: point)
        if folderID != nil && !outsideArmed {
            folderDocumentView?.autoscroll(with: event)
        } else {
            autoscroll(with: event)
        }
    }

    /// Evaluates whether a drag from an open folder is committed to dropping onto the desktop.
    /// Once `outsideArmed` latches, it remains true even if the pointer moves back over the area
    /// previously covered by the expanded folder overlay.
    nonisolated static func shouldDropOutsideFolder(
        folderOpen: Bool, pointInsideFolder: Bool, outsideArmed: Bool
    ) -> Bool {
        _ = pointInsideFolder
        return folderOpen && outsideArmed
    }

    private func currentRootTargetsForHitTest() -> [Target] {
        let active = previewPlacements ?? dragStartPlacements
        return active.map { Target(id: $0.id, frame: rootRect(for: $0)) }
    }

    private func scheduleLiveReflow(draggedID: UUID, to target: LauncherGridPoint, fromBase base: [LauncherGridPlacement]) {
        guard target != pendingReflowTarget else { return }
        reflowWork?.cancel()
        pendingReflowTarget = target
        let session = dragSessionID
        let cols = rootGridMetrics.columns
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.dragSessionID == session, self.draggedID == draggedID else { return }
            let solved = LauncherGridSolver.solveMove(
                draggedID: draggedID,
                to: target,
                in: base,
                columns: cols)
            self.applyPreviewPlacements(solved, draggedID: draggedID, animated: true)
        }
        reflowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reflowDebounceDelay, execute: work)
    }

    private func applyPreviewPlacements(
        _ next: [LauncherGridPlacement],
        draggedID: UUID,
        animated: Bool
    ) {
        guard next != previewPlacements else { return }
        previewPlacements = next

        let cell = rootGridMetrics.cell
        let neededHeight = CGFloat(next.map { $0.row + $0.height }.max() ?? 1) * cell + 24
        if neededHeight > frame.height {
            setFrameSize(NSSize(width: frame.width, height: neededHeight))
            if let bg = rootBackground, bg.frame.height < neededHeight {
                bg.frame.size.height = neededHeight
            }
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.reflowAnimationDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                context.allowsImplicitAnimation = true
                for placement in next where placement.id != draggedID {
                    guard let tile = rootTileViews[placement.id] else { continue }
                    let targetFrame = rootRect(for: placement)
                    if tile.frame != targetFrame {
                        tile.animator().frame = targetFrame
                    }
                }
            }
        } else {
            for placement in next where placement.id != draggedID {
                guard let tile = rootTileViews[placement.id] else { continue }
                let targetFrame = rootRect(for: placement)
                if tile.frame != targetFrame {
                    tile.frame = targetFrame
                }
            }
        }
    }

    private func basePlacementsForFolderDragOut(appID: UUID) -> [LauncherGridPlacement] {
        let existing = dragStartPlacements
        if existing.contains(where: { $0.id == appID }) { return existing }
        let maxRow = existing.map { $0.row + $0.height }.max() ?? 0
        return existing + [LauncherGridPlacement(id: appID, column: 0, row: maxRow, width: 1, height: 1)]
    }

    private func updateDragTarget(id: UUID, point: NSPoint) {
        let rawOutside = folderID != nil && !folderArea.contains(point)
        if rawOutside && !outsideArmed {
            // Waiting for the 280ms arming delay before committing to a desktop drop-out: keep the
            // visual indicator hidden so preview and drop behaviour never disagree.
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            reflowWork?.cancel()
            pendingReflowTarget = nil
            indicator?.isHidden = true
            return
        }

        // Case 1: Dragging a folder at desktop root (never merges; always live 2D push-away).
        if folderID == nil && isRootFolder(id) {
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            let span = rootSpan(for: id)
            let gridPt = targetGridPoint(forSpan: span, at: point)
            let w = min(rootGridMetrics.columns, max(1, span.columns))
            let preview = LauncherGridPlacement(id: id, column: gridPt.column, row: gridPt.row, width: w, height: span.rows)
            let origin = dragStartPlacements.first(where: { $0.id == id })
            let unchanged = origin?.column == gridPt.column && origin?.row == gridPt.row
            updateSlotIndicator(for: preview, unchanged: unchanged)
            scheduleLiveReflow(draggedID: id, to: gridPt, fromBase: dragStartPlacements)
            return
        }

        // Case 2: Dragging an app out of an open folder onto the desktop.
        let outside = Self.shouldDropOutsideFolder(
            folderOpen: folderID != nil,
            pointInsideFolder: folderArea.contains(point),
            outsideArmed: outsideArmed)
        if outside {
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            let gridPt = targetGridPoint(forSpan: (1, 1), at: point)
            let preview = LauncherGridPlacement(id: id, column: gridPt.column, row: gridPt.row, width: 1, height: 1)
            updateSlotIndicator(for: preview, unchanged: false)
            scheduleLiveReflow(draggedID: id, to: gridPt, fromBase: basePlacementsForFolderDragOut(appID: id))
            return
        }

        // Case 3: Dragging an app at desktop root — separate center 50%×50% merge zone from
        // outer edge push-away zone.
        if folderID == nil && isRootApp(id) {
            let span = rootSpan(for: id)
            let liveTargets = currentRootTargetsForHitTest()
            let mergeHit = liveTargets.first { candidate in
                candidate.id != id && Self.mergeZoneRect(for: candidate.frame).contains(point)
            }
            if let mergeHit {
                // Inside center 50%×50% merge zone: cancel pending push-away reflow so the target
                // tile does not dodge while the user pauses to merge.
                reflowWork?.cancel()
                pendingReflowTarget = nil
                if mergeHit.id != hoverID {
                    mergeWork?.cancel()
                    mergeArmed = false
                    hoverID = mergeHit.id
                    hoverSince = Date()
                    let session = dragSessionID
                    let targetID = mergeHit.id
                    let targetFrame = mergeHit.frame
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, self.dragSessionID == session,
                              self.draggedID == id, self.hoverID == targetID else { return }
                        self.mergeArmed = true
                        self.updateMergeIndicator(for: targetFrame)
                    }
                    mergeWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.mergeDwellDelay, execute: work)
                }
                if mergeArmed {
                    updateMergeIndicator(for: mergeHit.frame)
                } else {
                    let gridPt = targetGridPoint(forSpan: span, at: point)
                    let origin = dragStartPlacements.first(where: { $0.id == id })
                    let preview = LauncherGridPlacement(id: id, column: gridPt.column, row: gridPt.row, width: min(rootGridMetrics.columns, span.columns), height: span.rows)
                    updateSlotIndicator(for: preview, unchanged: origin?.column == gridPt.column && origin?.row == gridPt.row)
                }
                return
            }

            // Outside merge zone: cancel merge timer and run debounced 2D live push-away.
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            let gridPt = targetGridPoint(forSpan: span, at: point)
            let origin = dragStartPlacements.first(where: { $0.id == id })
            let unchanged = origin?.column == gridPt.column && origin?.row == gridPt.row
            let preview = LauncherGridPlacement(id: id, column: gridPt.column, row: gridPt.row, width: min(rootGridMetrics.columns, span.columns), height: span.rows)
            updateSlotIndicator(for: preview, unchanged: unchanged)
            scheduleLiveReflow(draggedID: id, to: gridPt, fromBase: dragStartPlacements)
            return
        }

        // Case 4: Reordering inside an open folder pop-up (in internal scroll document coordinates).
        let docPoint = folderDocumentView.map { $0.convert(point, from: self) } ?? point
        let resolved = Self.resolveDropTarget(at: docPoint, in: targets, excluding: id, spacing: spacing)
        if let resolved {
            var indicatorFrame = folderDocumentView.map { convert(resolved.target.frame, from: $0) }
                ?? resolved.target.frame
            if let scroll = folderScrollView {
                let clipRect = convert(scroll.bounds, from: scroll)
                indicatorFrame = indicatorFrame.intersection(clipRect)
            }
            if !indicatorFrame.isNull && indicatorFrame.width > 4 && indicatorFrame.height > 4 {
                updateSlotIndicatorFrame(indicatorFrame, unchanged: false)
            } else {
                indicator?.isHidden = true
            }
        } else {
            indicator?.isHidden = true
        }
    }

    private func updateSlotIndicator(for placement: LauncherGridPlacement?, unchanged: Bool) {
        guard let placement else {
            indicator?.isHidden = true
            return
        }
        updateSlotIndicatorFrame(rootRect(for: placement), unchanged: unchanged)
    }

    private func updateSlotIndicatorFrame(_ frame: NSRect, unchanged: Bool) {
        guard let indicator else { return }
        indicator.isHidden = false
        indicator.frame = frame
        indicator.layer?.cornerRadius = 13
        indicator.layer?.borderWidth = unchanged ? 1.2 : 1.5
        indicator.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(unchanged ? 0.35 : 0.60).cgColor
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(unchanged ? 0.07 : 0.14).cgColor
    }

    private func updateMergeIndicator(for frame: NSRect) {
        guard let indicator else { return }
        indicator.isHidden = false
        indicator.frame = frame
        indicator.layer?.cornerRadius = 13
        indicator.layer?.borderWidth = 2.5
        indicator.layer?.borderColor = NSColor.controlAccentColor.cgColor
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
    }

    func finish(_ id: UUID, event: NSEvent) -> Bool {
        guard draggedID == id else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point) else {
            cancelDrag()
            return true
        }
        let rawOutside = folderID != nil && !folderArea.contains(point)
        if rawOutside && !outsideArmed {
            cancelDrag()
            return true
        }

        // Release on desktop root for a folder.
        if folderID == nil && isRootFolder(id) {
            let span = rootSpan(for: id)
            let gridPt = targetGridPoint(forSpan: span, at: point)
            let cols = rootGridMetrics.columns
            let solved = LauncherGridSolver.solveMove(
                draggedID: id, to: gridPt, in: dragStartPlacements, columns: cols)
            let origin = dragStartPlacements.first(where: { $0.id == id })
            let unchanged = origin?.column == gridPt.column && origin?.row == gridPt.row
            completeRootLanding(
                id: id,
                solved: unchanged ? dragStartPlacements : solved,
                drop: unchanged ? nil : Drop(
                    target: nil, merge: false, after: false, outsideFolder: false,
                    gridTarget: gridPt, gridColumns: cols, solvedPlacements: solved))
            return true
        }

        // Release after dragging out of an open folder onto desktop.
        let outside = Self.shouldDropOutsideFolder(
            folderOpen: folderID != nil,
            pointInsideFolder: folderArea.contains(point),
            outsideArmed: outsideArmed)
        if outside {
            let gridPt = targetGridPoint(forSpan: (1, 1), at: point)
            let cols = rootGridMetrics.columns
            let solved = LauncherGridSolver.solveMove(
                draggedID: id, to: gridPt, in: basePlacementsForFolderDragOut(appID: id), columns: cols)
            completeRootLanding(
                id: id,
                solved: solved,
                drop: Drop(
                    target: nil, merge: false, after: false, outsideFolder: true,
                    gridTarget: gridPt, gridColumns: cols, solvedPlacements: solved))
            return true
        }

        // Release on desktop root for an app (merge vs 2D move).
        if folderID == nil && isRootApp(id) {
            let liveTargets = currentRootTargetsForHitTest()
            let mergeTarget = liveTargets.first { candidate in
                candidate.id != id && Self.mergeZoneRect(for: candidate.frame).contains(point)
            }
            let shouldMerge = mergeTarget != nil
                && hoverID == mergeTarget?.id
                && (mergeArmed || Date().timeIntervalSince(hoverSince) >= Self.mergeDwellDelay)
            if shouldMerge, let targetID = mergeTarget?.id {
                let targetFrame = mergeTarget!.frame
                completeMergeLanding(id: id, targetID: targetID, targetFrame: targetFrame)
                return true
            }
            let gridPt = targetGridPoint(forSpan: rootSpan(for: id), at: point)
            let cols = rootGridMetrics.columns
            let solved = LauncherGridSolver.solveMove(
                draggedID: id, to: gridPt, in: dragStartPlacements, columns: cols)
            let origin = dragStartPlacements.first(where: { $0.id == id })
            let unchanged = origin?.column == gridPt.column && origin?.row == gridPt.row
            completeRootLanding(
                id: id,
                solved: unchanged ? dragStartPlacements : solved,
                drop: unchanged ? nil : Drop(
                    target: nil, merge: false, after: false, outsideFolder: false,
                    gridTarget: gridPt, gridColumns: cols, solvedPlacements: solved))
            return true
        }

        // Release inside an open folder pop-up.
        if let scroll = folderScrollView {
            savedFolderScrollOriginY = scroll.contentView.bounds.origin.y
        }
        let docPoint = folderDocumentView.map { $0.convert(point, from: self) } ?? point
        let resolved = Self.resolveDropTarget(at: docPoint, in: targets, excluding: id, spacing: spacing)
        guard let resolved else {
            cancelDrag()
            return true
        }
        cancelDrag()
        onDrop?(id, Drop(target: resolved.target.id, merge: false, after: resolved.after, outsideFolder: false))
        return true
    }

    private func completeRootLanding(
        id: UUID,
        solved: [LauncherGridPlacement],
        drop: Drop?
    ) {
        let target = solved.first(where: { $0.id == id }).map { rootRect(for: $0) }
        let needsReflowAnimation = solved != previewPlacements
        lastLandingUsedReflowAnimation = needsReflowAnimation
        applyPreviewPlacements(solved, draggedID: id, animated: needsReflowAnimation)
        commitLanding(id: id, solved: solved, drop: drop, target: target)
    }

    private func completeMergeLanding(id: UUID, targetID: UUID, targetFrame: NSRect) {
        let drop = Drop(target: targetID, merge: true, after: false, outsideFolder: false)
        commitLanding(id: id, solved: dragStartPlacements, drop: drop, target: targetFrame)
    }

    /// Commit on mouse-up. The remaining animation is a noninteractive overlay that can be
    /// discarded at any time, without changing the saved layout or preventing another drag.
    private func commitLanding(
        id: UUID, solved: [LauncherGridPlacement], drop: Drop?, target: NSRect?
    ) {
        outsideWork?.cancel()
        outsideWork = nil
        mergeWork?.cancel()
        mergeWork = nil
        reflowWork?.cancel()
        reflowWork = nil
        outsideArmed = false
        mergeArmed = false
        hoverID = nil

        let overlay = ghost
        finishLandingImmediately(id: id, solved: solved, drop: drop)
        guard let overlay, let target else { return }
        landingGhost?.removeFromSuperview()
        landingGhost = overlay
        addSubview(overlay)
        let destination = NSRect(
            x: target.midX - overlay.frame.width / 2,
            y: target.midY - overlay.frame.height / 2,
            width: overlay.frame.width, height: overlay.frame.height)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.landingAnimationDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            context.allowsImplicitAnimation = true
            overlay.animator().frame = destination
            overlay.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak overlay] in
            Task { @MainActor in
                guard let self, let overlay, self.landingGhost === overlay else { return }
                overlay.removeFromSuperview()
                self.landingGhost = nil
            }
        })
    }

    private func finishLandingImmediately(
        id: UUID,
        solved: [LauncherGridPlacement],
        drop: Drop?
    ) {
        if let tile = hiddenDraggedTile {
            if let placement = solved.first(where: { $0.id == id }) {
                tile.frame = rootRect(for: placement)
            }
            tile.alphaValue = hiddenDraggedTileAlpha
        }
        hiddenDraggedTile = nil
        hiddenDraggedTileAlpha = 1
        ghost?.removeFromSuperview()
        indicator?.removeFromSuperview()
        ghost = nil
        indicator = nil
        if drop?.outsideFolder != true {
            rootBackground?.alphaValue = Self.dimmedRootAlpha
            folderForeground?.alphaValue = 1
        }
        draggedID = nil
        dragGrabOffset = nil
        dragStartHeight = nil
        dragStartBackgroundHeight = nil
        dragStartPlacements = []
        previewPlacements = nil
        pendingReflowTarget = nil
        onDragging?(false)
        if let drop {
            onDrop?(id, drop)
        }
    }

    func cancelDrag() {
        let wasDragging = draggedID != nil
        landingGhost?.removeFromSuperview()
        landingGhost = nil
        dragSessionID &+= 1
        outsideWork?.cancel()
        outsideWork = nil
        mergeWork?.cancel()
        mergeWork = nil
        reflowWork?.cancel()
        reflowWork = nil
        pendingReflowTarget = nil
        outsideArmed = false
        mergeArmed = false
        hoverID = nil
        rootBackground?.alphaValue = Self.dimmedRootAlpha
        folderForeground?.alphaValue = 1

        let restorePlacements = dragStartPlacements
        let shouldRestore = !restorePlacements.isEmpty && previewPlacements != restorePlacements
        let restoreHeight = dragStartHeight
        let restoreBgHeight = dragStartBackgroundHeight
        let restoredTile = hiddenDraggedTile
        let restoredAlpha = hiddenDraggedTileAlpha
        hiddenDraggedTile = nil
        hiddenDraggedTileAlpha = 1
        draggedID = nil
        dragGrabOffset = nil
        dragStartHeight = nil
        dragStartBackgroundHeight = nil
        dragStartPlacements = []
        previewPlacements = nil
        ghost?.removeFromSuperview()
        indicator?.removeFromSuperview()
        ghost = nil
        indicator = nil

        if let restoreHeight, abs(frame.height - restoreHeight) > 0.5 {
            setFrameSize(NSSize(width: frame.width, height: restoreHeight))
        }
        if let restoreBgHeight, let bg = rootBackground, abs(bg.frame.height - restoreBgHeight) > 0.5 {
            bg.frame.size.height = restoreBgHeight
        }

        restoredTile?.alphaValue = restoredAlpha
        if shouldRestore {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.reflowAnimationDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                context.allowsImplicitAnimation = true
                for placement in restorePlacements {
                    guard let tile = rootTileViews[placement.id] else { continue }
                    let originFrame = rootRect(for: placement)
                    if tile.frame != originFrame {
                        tile.animator().frame = originFrame
                    }
                }
            }
        }
        if wasDragging { onDragging?(false) }
    }
}
