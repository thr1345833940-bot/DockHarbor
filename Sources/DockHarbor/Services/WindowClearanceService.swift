import AppKit
import ApplicationServices

/// Keeps ordinary application windows clear of persistently visible DockHarbor bars across every
/// display — including secondary monitors and Splits virtual screens where macOS's single system
/// Dock cannot reserve `visibleFrame` space.
@MainActor
final class WindowClearanceService {
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            syncPoll()
            if isEnabled { scheduleFullSweep() }
        }
    }

    var obstacles: [CGDirectDisplayID: DisplayBarObstacle] = [:] {
        didSet {
            guard obstacles != oldValue else { return }
            refusalBackoff.removeAll()
            syncPoll()
            if isEnabled && !obstacles.isEmpty { scheduleFullSweep() }
        }
    }

    private struct WindowKey: Hashable {
        var pid: pid_t
        var elementHash: CFHashCode
    }

    private struct RefusalRecord {
        var frame: CGRect
        var recordedAt: Date
    }

    private var pendingPIDs: Set<pid_t> = []
    private var pendingFullSweep = false
    private var pendingWork: DispatchWorkItem?
    private var refusalBackoff: [WindowKey: RefusalRecord] = [:]
    private var poll: Poll?

    private static let debounce: TimeInterval = 0.12
    private static let dragRetryDelay: TimeInterval = 0.16
    /// Periodic safety net for apps (e.g. some Electron builds) that omit move/resize AX events.
    private static let pollInterval: TimeInterval = 2.5
    /// Avoid thrashing windows whose minimum height/width prevents fitting inside the work area.
    private static let refusalCooldown: TimeInterval = 10.0

    func noteGeometryChange(pid: pid_t) {
        guard isEnabled, !obstacles.isEmpty, pid != WindowService.ownPID else { return }
        pendingPIDs.insert(pid)
        scheduleFlush(delay: Self.debounce)
    }

    func scheduleFullSweep() {
        guard isEnabled, !obstacles.isEmpty else { return }
        pendingFullSweep = true
        scheduleFlush(delay: Self.debounce)
    }

    func stop() {
        pendingWork?.cancel()
        pendingWork = nil
        pendingPIDs.removeAll()
        pendingFullSweep = false
        poll?.invalidate()
        poll = nil
    }

    private func syncPoll() {
        let shouldRun = isEnabled && !obstacles.isEmpty
        if shouldRun && poll == nil {
            poll = Poll(every: Self.pollInterval, tolerance: 0.5) { [weak self] in
                self?.scheduleFullSweep()
            }
        } else if !shouldRun {
            poll?.invalidate()
            poll = nil
        }
    }

    private func scheduleFlush(delay: TimeInterval) {
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func flush() {
        pendingWork = nil
        guard isEnabled, !obstacles.isEmpty, AXIsProcessTrusted() else {
            pendingPIDs.removeAll()
            pendingFullSweep = false
            return
        }
        // Never fight an active mouse drag or resize gesture; check again right after release.
        if NSEvent.pressedMouseButtons & 1 != 0 {
            scheduleFlush(delay: Self.dragRetryDelay)
            return
        }

        let full = pendingFullSweep
        let pids: [pid_t]
        if full {
            pids = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated }
                .map(\.processIdentifier)
        } else {
            pids = Array(pendingPIDs)
        }
        pendingPIDs.removeAll()
        pendingFullSweep = false

        enforce(pids: pids)
    }

    private func enforce(pids: [pid_t]) {
        let screens = NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, CGRect)? in
            guard let id = ScreenMetrics.displayID(of: screen) else { return nil }
            return (id, CGDisplayBounds(id))
        }
        let allBounds = screens.map(\.1)
        guard !allBounds.isEmpty else { return }

        let now = Date()
        // Drop expired refusal entries so a window moved later is checked fresh.
        refusalBackoff = refusalBackoff.filter { now.timeIntervalSince($0.value.recordedAt) < Self.refusalCooldown }

        for pid in pids where pid != WindowService.ownPID {
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular, !app.isHidden, !app.isTerminated else { continue }
            enforce(pid: pid, screens: screens, allBounds: allBounds, now: now)
        }
    }

    private func enforce(
        pid: pid_t,
        screens: [(CGDirectDisplayID, CGRect)],
        allBounds: [CGRect],
        now: Date
    ) {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, WindowService.messagingTimeout)

        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let elements = value as? [AXUIElement] else { return }

        for element in elements {
            AXUIElementSetMessagingTimeout(element, WindowService.messagingTimeout)
            guard stringAttribute(element, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
                  boolAttribute(element, kAXMinimizedAttribute) != true,
                  boolAttribute(element, "AXFullScreen") != true,
                  let origin = pointAttribute(element, kAXPositionAttribute),
                  let size = sizeAttribute(element, kAXSizeAttribute)
            else { continue }

            let current = CGRect(origin: origin, size: size)
            guard let ownerIndex = WindowClearance.owningDisplay(for: current, screens: allBounds) else {
                continue
            }
            let displayID = screens[ownerIndex].0
            guard let obstacle = obstacles[displayID] else { continue }

            let canMove = isSettable(element, kAXPositionAttribute)
            let canResize = isSettable(element, kAXSizeAttribute)
            guard canMove || canResize else { continue }

            guard let target = WindowClearance.adjustedFrame(
                window: current, obstacle: obstacle, allScreens: allBounds, canResize: canResize)
            else { continue }

            let key = WindowKey(pid: pid, elementHash: CFHash(element))
            if let prior = refusalBackoff[key], rectsClose(prior.frame, current, tolerance: 2) {
                continue
            }

            apply(target: target, current: current, element: element, obstacle: obstacle,
                  canMove: canMove, canResize: canResize)

            // Verify whether the app honored the change; if it stayed at the same frame (e.g. min
            // window size larger than available space), back off temporarily.
            if let afterOrigin = pointAttribute(element, kAXPositionAttribute),
               let afterSize = sizeAttribute(element, kAXSizeAttribute) {
                let after = CGRect(origin: afterOrigin, size: afterSize)
                if rectsClose(after, current, tolerance: 2) {
                    refusalBackoff[key] = RefusalRecord(frame: current, recordedAt: now)
                } else {
                    refusalBackoff.removeValue(forKey: key)
                }
            }
        }
    }

    private func apply(
        target: CGRect,
        current: CGRect,
        element: AXUIElement,
        obstacle: DisplayBarObstacle,
        canMove: Bool,
        canResize: Bool
    ) {
        let needsMove = canMove && (abs(target.origin.x - current.origin.x) > 1
            || abs(target.origin.y - current.origin.y) > 1)
        let needsResize = canResize && (abs(target.size.width - current.size.width) > 1
            || abs(target.size.height - current.size.height) > 1)

        if needsMove { setPoint(target.origin, on: element) }
        if needsResize { setSize(target.size, on: element) }

        // If macOS pushed a shifted window back down under a menu bar, trim its height instead.
        if obstacle.edge == .bottom, needsMove, canResize,
           let actualOrigin = pointAttribute(element, kAXPositionAttribute),
           let actualSize = sizeAttribute(element, kAXSizeAttribute),
           actualOrigin.y + actualSize.height > obstacle.workArea.maxY + WindowClearance.tolerance {
            let trimmed = CGSize(
                width: actualSize.width,
                height: max(1, (obstacle.workArea.maxY - actualOrigin.y).rounded(.down)))
            setSize(trimmed, on: element)
        }
    }

    private func rectsClose(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.origin.x - b.origin.x) <= tolerance
            && abs(a.origin.y - b.origin.y) <= tolerance
            && abs(a.size.width - b.size.width) <= tolerance
            && abs(a.size.height - b.size.height) <= tolerance
    }

    // MARK: - AX helpers

    private func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value else { return nil }
        if CFGetTypeID(value) == CFBooleanGetTypeID() { return CFBooleanGetValue((value as! CFBoolean)) }
        return (value as? NSNumber)?.boolValue
    }

    private func pointAttribute(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let axValue = value, CFGetTypeID(axValue) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(axValue as! AXValue, .cgPoint, &point) ? point : nil
    }

    private func sizeAttribute(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let axValue = value, CFGetTypeID(axValue) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(axValue as! AXValue, .cgSize, &size) ? size : nil
    }

    private func setPoint(_ point: CGPoint, on element: AXUIElement) {
        var mutable = point
        guard let value = AXValueCreate(.cgPoint, &mutable) else { return }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    private func setSize(_ size: CGSize, on element: AXUIElement) {
        var mutable = size
        guard let value = AXValueCreate(.cgSize, &mutable) else { return }
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
    }
}
