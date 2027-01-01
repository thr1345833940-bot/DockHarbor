import AppKit
import ApplicationServices
import os

private let clearanceLog = Logger(
    subsystem: "io.github.thr1345833940-bot.DockHarbor", category: "WindowClearance")

/// Keeps ordinary application windows clear of persistently visible DockHarbor bars across every
/// display — including secondary monitors and Splits virtual screens where macOS's single system
/// Dock cannot reserve `visibleFrame` space.
///
/// All cross-process Accessibility IPC and `CGWindowList` pre-filtering run on a dedicated serial
/// utility queue so slow or unresponsive third-party apps can never stall the main thread.
@MainActor
final class WindowClearanceService {
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            invalidateActiveWork()
            syncPoll()
            if isEnabled { scheduleFullSweep() }
        }
    }

    var obstacles: [CGDirectDisplayID: DisplayBarObstacle] = [:] {
        didSet {
            guard obstacles != oldValue else { return }
            invalidateActiveWork()
            worker.resetBackoff()
            syncPoll()
            if isEnabled && !obstacles.isEmpty { scheduleFullSweep() }
        }
    }

    var eligiblePIDs: () -> Set<pid_t> = { [] }
    private var stopped = false

    private var pendingPIDs: Set<pid_t> = []
    private var pendingFullSweep = false
    private var pendingWork: DispatchWorkItem?
    private var isWorkerRunning = false
    private var obstacleGeneration: UInt64 = 0
    private var poll: Poll?

    private let worker = Worker()

    private static let debounce: TimeInterval = 0.12
    private static let dragRetryDelay: TimeInterval = 0.16

    static func deferWhileDragging(buttons: Int, schedule: (TimeInterval) -> Void) -> Bool {
        guard buttons & 1 != 0 else { return false }
        schedule(Self.dragRetryDelay)
        return true
    }
    private static let settleRecheckDelay: TimeInterval = 0.35
    /// Periodic safety net for apps (e.g. some Electron builds) that omit move/resize AX events.
    /// Uses `CGWindowList` geometric pre-filtering off the main thread so idle sweeps do zero AX IPC.
    private static let pollInterval: TimeInterval = 1.5

    func noteGeometryChange(pid: pid_t) {
        guard !stopped, isEnabled, !obstacles.isEmpty, pid != WindowService.ownPID else { return }
        pendingPIDs.insert(pid)
        scheduleFlush(delay: Self.debounce)
    }

    func scheduleFullSweep() {
        guard !stopped, isEnabled, !obstacles.isEmpty else { return }
        pendingFullSweep = true
        scheduleFlush(delay: Self.debounce)
    }

    private func invalidateActiveWork() {
        obstacleGeneration &+= 1
        worker.setGeneration(obstacleGeneration)
    }

    func stop() {
        stopped = true
        invalidateActiveWork()
        pendingWork?.cancel()
        pendingWork = nil
        pendingPIDs.removeAll()
        pendingFullSweep = false
        poll?.invalidate()
        poll = nil
    }

    private func syncPoll() {
        let shouldRun = !stopped && isEnabled && !obstacles.isEmpty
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
        guard !stopped, isEnabled, !obstacles.isEmpty, AXIsProcessTrusted() else {
            pendingPIDs.removeAll()
            pendingFullSweep = false
            return
        }
        // Never fight an active mouse drag or resize gesture; check again right after release.
        if Self.deferWhileDragging(buttons: NSEvent.pressedMouseButtons, schedule: scheduleFlush(delay:)) {
            return
        }
        // Coalesce while a background pass is already in flight; completion will re-flush.
        guard !isWorkerRunning else { return }

        let full = pendingFullSweep
        let requestedPIDs = pendingPIDs
        pendingPIDs.removeAll()
        pendingFullSweep = false

        let eligiblePIDs = self.eligiblePIDs()
        guard !eligiblePIDs.isEmpty else { return }

        let screens: [(CGDirectDisplayID, CGRect)] = NSScreen.screens.compactMap { screen in
            guard let id = ScreenMetrics.displayID(of: screen) else { return nil }
            return (id, CGDisplayBounds(id))
        }
        guard !screens.isEmpty else { return }

        let snapshot = WorkRequest(
            fullSweep: full,
            requestedPIDs: requestedPIDs.intersection(eligiblePIDs),
            eligiblePIDs: eligiblePIDs,
            screens: screens,
            obstacles: obstacles,
            generation: obstacleGeneration)

        isWorkerRunning = true
        let worker = self.worker
        worker.run(snapshot) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isWorkerRunning = false
                guard !self.stopped, self.isEnabled else { return }
                guard snapshot.generation == self.obstacleGeneration else {
                    self.scheduleFullSweep()
                    return
                }
                if result.dragInterrupted {
                    if snapshot.fullSweep {
                        self.pendingFullSweep = true
                    } else {
                        self.pendingPIDs.formUnion(snapshot.requestedPIDs)
                    }
                    self.scheduleFlush(delay: Self.dragRetryDelay)
                } else if self.pendingFullSweep || !self.pendingPIDs.isEmpty {
                    self.scheduleFlush(delay: Self.debounce)
                } else if !result.adjustedPIDs.isEmpty {
                    // Re-check once after animations settle (e.g. macOS green zoom/tile or
                    // Electron restore) so late bounce-backs are caught immediately.
                    self.pendingPIDs.formUnion(result.adjustedPIDs)
                    self.scheduleFlush(delay: Self.settleRecheckDelay)
                }
            }
        }
    }

    // MARK: - Background worker

    private struct WorkRequest: Sendable {
        var fullSweep: Bool
        var requestedPIDs: Set<pid_t>
        var eligiblePIDs: Set<pid_t>
        var screens: [(CGDirectDisplayID, CGRect)]
        var obstacles: [CGDirectDisplayID: DisplayBarObstacle]
        var generation: UInt64
    }

    private struct WorkResult: Sendable {
        var dragInterrupted: Bool = false
        var adjustedPIDs: Set<pid_t> = []
    }

    private final class Worker: @unchecked Sendable {
        private struct WindowKey: Hashable {
            var pid: pid_t
            var elementHash: CFHashCode
        }

        private struct RefusalRecord {
            var frame: CGRect
            var recordedAt: Date
        }

        private let activeGeneration = OSAllocatedUnfairLock(initialState: UInt64(0))

        func setGeneration(_ generation: UInt64) {
            activeGeneration.withLock { $0 = generation }
        }

        private func isCurrent(_ generation: UInt64) -> Bool {
            activeGeneration.withLock { $0 == generation }
        }

        private let queue = DispatchQueue(label: "com.dockharbor.window-clearance", qos: .utility)
        private var refusalBackoff: [WindowKey: RefusalRecord] = [:]
        private var slowAppBackoff: [pid_t: Date] = [:]

        /// Avoid thrashing windows whose minimum height/width prevents fitting inside the work area.
        private static let refusalCooldown: TimeInterval = 10.0
        /// Off-main-thread timeout for AX reads/writes. Window resizes in Chromium, Electron, and
        /// WebKit apps synchronously trigger layout and can exceed the 120ms bar-scan budget.
        private static let axTimeout: Float = 0.5
        /// Back off unresponsive apps on safety sweeps so one hung process never starves others.
        private static let slowAppThreshold: TimeInterval = 0.8
        private static let slowAppCooldown: TimeInterval = 15.0

        func resetBackoff() {
            queue.async { [weak self] in
                self?.refusalBackoff.removeAll()
                self?.slowAppBackoff.removeAll()
            }
        }

        func run(_ request: WorkRequest, completion: @escaping @Sendable (WorkResult) -> Void) {
            queue.async { [weak self] in
                guard let self else { completion(WorkResult()); return }
                let result = self.process(request)
                completion(result)
            }
        }

        private func process(_ request: WorkRequest) -> WorkResult {
            let now = Date()
            refusalBackoff = refusalBackoff.filter { now.timeIntervalSince($0.value.recordedAt) < Self.refusalCooldown }
            slowAppBackoff = slowAppBackoff.filter { $0.value > now }

            let targetPIDs: Set<pid_t>
            if request.fullSweep {
                // Zero-IPC geometric pre-filter: only query AX for PIDs that currently have an
                // onscreen layer-0 window overlapping one of our visible bar obstacles.
                let onscreen = Self.onscreenLayer0Windows(eligiblePIDs: request.eligiblePIDs)
                var intruding = WindowClearance.intrudingPIDs(
                    windows: onscreen,
                    obstacles: request.obstacles,
                    screens: request.screens)
                intruding.formUnion(request.requestedPIDs)
                targetPIDs = intruding
            } else {
                targetPIDs = request.requestedPIDs
            }

            guard !targetPIDs.isEmpty else { return WorkResult() }

            let allBounds = request.screens.map(\.1)
            var result = WorkResult()

            for pid in targetPIDs {
                guard isCurrent(request.generation) else { break }
                if request.fullSweep, let until = slowAppBackoff[pid], until > now {
                    continue
                }
                if Self.isPrimaryMouseButtonDown() {
                    result.dragInterrupted = true
                    break
                }
                let started = ProcessInfo.processInfo.systemUptime
                let outcome = enforce(
                    pid: pid,
                    screens: request.screens,
                    allBounds: allBounds,
                    obstacles: request.obstacles,
                    generation: request.generation,
                    now: now)
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                if outcome.timedOut || elapsed > Self.slowAppThreshold {
                    slowAppBackoff[pid] = now.addingTimeInterval(Self.slowAppCooldown)
                }
                if outcome.adjusted {
                    result.adjustedPIDs.insert(pid)
                }
                if outcome.dragInterrupted {
                    result.dragInterrupted = true
                    break
                }
            }
            return result
        }

        private func enforce(
            pid: pid_t,
            screens: [(CGDirectDisplayID, CGRect)],
            allBounds: [CGRect],
            obstacles: [CGDirectDisplayID: DisplayBarObstacle],
            generation: UInt64,
            now: Date
        ) -> (timedOut: Bool, dragInterrupted: Bool, adjusted: Bool) {
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, Self.axTimeout)

            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
            if status == .cannotComplete {
                clearanceLog.info("pid=\(pid) AXWindows timed out / cannotComplete")
                return (true, false, false)
            }
            var elements = (status == .success ? (value as? [AXUIElement]) : nil) ?? []
            if elements.isEmpty {
                for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
                    var found: CFTypeRef?
                    if AXUIElementCopyAttributeValue(application, attribute as CFString, &found) == .success,
                       let found {
                        let win = found as! AXUIElement
                        if !elements.contains(where: { CFEqual($0, win) }) {
                            elements.append(win)
                        }
                    }
                }
            }
            guard !elements.isEmpty else {
                if status != .success {
                    clearanceLog.info("pid=\(pid) AXWindows failed status=\(status.rawValue)")
                }
                return (false, false, false)
            }

            var enhancedUI = EnhancedUISuspension()
            var adjustedAny = false
            defer {
                enhancedUI.restore {
                    AXUIElementSetAttributeValue(
                        application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                }
            }

            for element in elements {
                guard isCurrent(generation) else { break }
                AXUIElementSetMessagingTimeout(element, Self.axTimeout)
                guard let origin = pointAttribute(element, kAXPositionAttribute),
                      let size = sizeAttribute(element, kAXSizeAttribute)
                else { continue }

                let current = CGRect(origin: origin, size: size)
                guard let ownerIndex = WindowClearance.owningDisplay(for: current, screens: allBounds) else {
                    continue
                }
                let displayID = screens[ownerIndex].0
                guard let obstacle = obstacles[displayID] else { continue }

                // Reject non-intruding windows before asking subrole/minimized/fullScreen/settable.
                guard WindowClearance.intrudes(window: current, obstacle: obstacle, allScreens: allBounds) else {
                    continue
                }

                let subrole = stringAttribute(element, kAXSubroleAttribute)
                let minimized = boolAttribute(element, kAXMinimizedAttribute) == true
                let fullScreen = boolAttribute(element, "AXFullScreen") == true
                guard WindowClearance.isEligibleSubrole(subrole, size: size),
                      !minimized,
                      !fullScreen
                else {
                    clearanceLog.info(
                        "pid=\(pid) skip intruding frame=\(NSStringFromRect(current), privacy: .public) subrole=\(subrole ?? "nil", privacy: .public) min=\(minimized) fs=\(fullScreen)")
                    continue
                }

                let key = WindowKey(pid: pid, elementHash: CFHash(element))
                if let prior = refusalBackoff[key], rectsClose(prior.frame, current, tolerance: 2) {
                    continue
                }

                let canMove = isSettable(element, kAXPositionAttribute)
                let canResize = isSettable(element, kAXSizeAttribute)
                guard canMove || canResize else {
                    clearanceLog.info(
                        "pid=\(pid) not settable frame=\(NSStringFromRect(current), privacy: .public)")
                    continue
                }

                guard let target = WindowClearance.adjustedFrame(
                    window: current, obstacle: obstacle, allScreens: allBounds, canResize: canResize)
                else { continue }

                // Re-verify drag state right before mutating window geometry so background reads
                // cannot race against a drag gesture that began mid-sweep.
                guard isCurrent(generation) else { break }
                if Self.isPrimaryMouseButtonDown() {
                    return (false, true, adjustedAny)
                }

                // Chromium / Electron / WebKit apps often ignore or mis-apply AX size/position writes
                // while `AXEnhancedUserInterface` is enabled. Temporarily disable it during mutation.
                enhancedUI.suspendIfNeeded(
                    enabled: { boolAttribute(application, "AXEnhancedUserInterface") == true },
                    disable: {
                        isCurrent(generation) && AXUIElementSetAttributeValue(
                            application, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) == .success
                    })

                let (moveErr, sizeErr) = apply(
                    target: target, current: current, element: element, obstacle: obstacle,
                    canMove: canMove, canResize: canResize, generation: generation)

                // Verify whether the app honored the change; if it stayed at the same frame (e.g. min
                // window size larger than available space), back off temporarily.
                if let afterOrigin = pointAttribute(element, kAXPositionAttribute),
                   let afterSize = sizeAttribute(element, kAXSizeAttribute) {
                    let after = CGRect(origin: afterOrigin, size: afterSize)
                    if rectsClose(after, current, tolerance: 2) {
                        refusalBackoff[key] = RefusalRecord(frame: current, recordedAt: now)
                        clearanceLog.info(
                            "pid=\(pid) refused frame=\(NSStringFromRect(current), privacy: .public) target=\(NSStringFromRect(target), privacy: .public) moveErr=\(moveErr.rawValue) sizeErr=\(sizeErr.rawValue) enhanced=\(enhancedUI.isSuspended)")
                    } else {
                        refusalBackoff.removeValue(forKey: key)
                        adjustedAny = true
                        clearanceLog.info(
                            "pid=\(pid) adjusted \(NSStringFromRect(current), privacy: .public) -> \(NSStringFromRect(after), privacy: .public)")
                    }
                }
            }
            return (false, false, adjustedAny)
        }

        private static func onscreenLayer0Windows(eligiblePIDs: Set<pid_t>) -> [(pid: pid_t, bounds: CGRect)] {
            let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
                return []
            }
            var result: [(pid: pid_t, bounds: CGRect)] = []
            for entry in list {
                guard (entry[kCGWindowLayer as String] as? Int) == 0,
                      let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                      eligiblePIDs.contains(pid),
                      let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: dict),
                      bounds.width > 1, bounds.height > 1
                else { continue }
                result.append((pid, bounds))
            }
            return result
        }

        private static func isPrimaryMouseButtonDown() -> Bool {
            CGEventSource.buttonState(.combinedSessionState, button: .left)
        }

        @discardableResult
        private func apply(
            target: CGRect,
            current: CGRect,
            element: AXUIElement,
            obstacle: DisplayBarObstacle,
            canMove: Bool,
            canResize: Bool,
            generation: UInt64
        ) -> (moveErr: AXError, sizeErr: AXError) {
            let needsMove = canMove && (abs(target.origin.x - current.origin.x) > 1
                || abs(target.origin.y - current.origin.y) > 1)
            let needsResize = canResize && (abs(target.size.width - current.size.width) > 1
                || abs(target.size.height - current.size.height) > 1)

            func writeSize(_ size: CGSize) -> AXError {
                guard isCurrent(generation), !Self.isPrimaryMouseButtonDown() else { return .cannotComplete }
                return setSize(size, on: element)
            }
            func writePoint(_ point: CGPoint) -> AXError {
                guard isCurrent(generation), !Self.isPrimaryMouseButtonDown() else { return .cannotComplete }
                return setPoint(point, on: element)
            }

            var moveErr: AXError = .success
            var sizeErr: AXError = .success

            if needsMove && needsResize {
                // Shrink before moving so macOS screen-edge constraints do not fight the move,
                // then re-apply size if the app reset dimensions during the move.
                sizeErr = writeSize(target.size)
                moveErr = writePoint(target.origin)
                if let actualSize = sizeAttribute(element, kAXSizeAttribute),
                   abs(actualSize.width - target.size.width) > WindowClearance.tolerance
                    || abs(actualSize.height - target.size.height) > WindowClearance.tolerance {
                    sizeErr = writeSize(target.size)
                }
            } else {
                if needsMove { moveErr = writePoint(target.origin) }
                if needsResize { sizeErr = writeSize(target.size) }
            }

            // If macOS pushed a shifted window back down under a menu bar, trim its height instead.
            if obstacle.edge == .bottom, needsMove, canResize,
               let actualOrigin = pointAttribute(element, kAXPositionAttribute),
               let actualSize = sizeAttribute(element, kAXSizeAttribute),
               actualOrigin.y + actualSize.height > obstacle.workArea.maxY + WindowClearance.tolerance {
                let trimmed = CGSize(
                    width: actualSize.width,
                    height: max(1, (obstacle.workArea.maxY - actualOrigin.y).rounded(.down)))
                sizeErr = writeSize(trimmed)
            }
            return (moveErr, sizeErr)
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

        @discardableResult
        private func setPoint(_ point: CGPoint, on element: AXUIElement) -> AXError {
            var mutable = point
            guard let value = AXValueCreate(.cgPoint, &mutable) else { return .failure }
            return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        }

        @discardableResult
        private func setSize(_ size: CGSize, on element: AXUIElement) -> AXError {
            var mutable = size
            guard let value = AXValueCreate(.cgSize, &mutable) else { return .failure }
            return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        }
    }
}

struct EnhancedUISuspension {
    private(set) var isSuspended = false

    mutating func suspendIfNeeded(enabled: () -> Bool, disable: () -> Bool) {
        guard !isSuspended, enabled() else { return }
        if disable() {
            isSuspended = true
        }
    }

    mutating func restore(_ enable: () -> Void) {
        guard isSuspended else { return }
        enable()
        isSuspended = false
    }
}
