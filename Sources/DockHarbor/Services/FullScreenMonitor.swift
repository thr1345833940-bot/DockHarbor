import AppKit

/// Tracks which displays are currently showing a native full-screen space.
///
/// **This needs Accessibility.** There is no public API for "is the active space full-screen", and
/// the obvious permission-free guess — look for a window that covers the whole display — does not
/// work: an ordinary window the user has sized to fill the screen is byte-for-byte identical to a
/// full-screen one. Measured on macOS 26.6, that heuristic reported a plain editor window as
/// full-screen continuously, so it was removed rather than shipped as a source of random misbehaviour.
///
/// Without Accessibility this reports nothing, which makes the full-screen setting behave as
/// "Always Show" — the safe direction to fail in.
@MainActor
final class FullScreenMonitor {
    private(set) var fullScreenDisplays: Set<CGDirectDisplayID> = []
    var onChange: (() -> Void)?

    private let windows: WindowService
    private let queryQueue = DispatchQueue(label: "com.dockharbor.fullscreen-monitor", qos: .userInitiated)
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
    private var pendingResamples: [DispatchWorkItem] = []
    private var pendingActivation: DispatchWorkItem?
    private var requestGeneration: UInt64 = 0
    private struct Query: Sendable {
        let generation: UInt64
        let pid: pid_t
        let displayBounds: [(CGDirectDisplayID, CGRect)]
    }
    private var queries = LatestFullScreenQuery<Query>()
    /// Displays the window sweep found a full-screen window on. The frontmost check below is
    /// immediate but sees only one app; the sweep sees every app, including one sitting full-screen
    /// on a display the user is not currently looking at.
    private var sweepDisplays: [pid_t: Set<CGDirectDisplayID>] = [:]

    /// The space transition animates for about a second, and Electron/browsers can take slightly
    /// longer before AX reports the settled full-screen state, so resample across the transition.
    private static let spaceChangeDelays: [TimeInterval] = [0.35, 0.9, 1.6]
    /// Coalesce rapid app switches without burning two extra AX polls after every normal activation.
    private static let activationDebounce: TimeInterval = 0.04

    var requiresAccessibility: Bool { !windows.isTrusted }

    init(windows: WindowService) {
        self.windows = windows

        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh(forSpaceChange: true) }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh(forSpaceChange: false) }
        })
        refresh()
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in observers { center.removeObserver(token) }
    }

    func scheduleRefresh(forSpaceChange: Bool = true) {
        requestGeneration &+= 1
        queries.clearPending()
        pendingActivation?.cancel()
        pendingActivation = nil

        if forSpaceChange {
            for work in pendingResamples { work.cancel() }
            pendingResamples.removeAll(keepingCapacity: true)
            refresh()
            for delay in FullScreenMonitor.spaceChangeDelays {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.refresh() }
                }
                pendingResamples.append(work)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        } else {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.refresh() }
            }
            pendingActivation = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.activationDebounce, execute: work)
        }
    }

    func setSweepDisplays(_ displays: [pid_t: Set<CGDirectDisplayID>]) {
        guard sweepDisplays != displays else { return }
        sweepDisplays = displays
        refresh()
    }

    func refresh() {
        requestGeneration &+= 1
        guard let frontmost = NSWorkspace.shared.frontmostApplication, windows.isTrusted else {
            queries.clearPending()
            applyDetected(windows.isTrusted ? FullScreenObservation.combined(sweepDisplays) : [])
            return
        }
        let displayBounds: [(CGDirectDisplayID, CGRect)] = NSScreen.screens.compactMap { screen in
            guard let id = ScreenMetrics.displayID(of: screen) else { return nil }
            return (id, CGDisplayBounds(id))
        }
        let request = Query(generation: requestGeneration, pid: frontmost.processIdentifier, displayBounds: displayBounds)
        if let next = queries.submit(request) { run(next) }
    }

    private func run(_ request: Query) {
        queryQueue.async { [weak self] in
            let observation = WindowService.queryFullScreenDisplays(
                pid: request.pid, displayBounds: request.displayBounds)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.requestGeneration == request.generation {
                    self.applyDetected(observation.merging(pid: request.pid, with: self.sweepDisplays))
                }
                if let next = self.queries.complete() { self.run(next) }
            }
        }
    }

    private func applyDetected(_ detected: Set<CGDirectDisplayID>) {
        guard detected != fullScreenDisplays else { return }
        fullScreenDisplays = detected
        onChange?()
    }

    func isFullScreen(_ display: CGDirectDisplayID?) -> Bool {
        guard let display else { return false }
        return fullScreenDisplays.contains(display)
    }
}


struct FullScreenObservation: Sendable {
    var displays: Set<CGDirectDisplayID> = []
    var complete = false

    static func combined(_ byPID: [pid_t: Set<CGDirectDisplayID>]) -> Set<CGDirectDisplayID> {
        byPID.values.reduce(into: []) { $0.formUnion($1) }
    }

    func merging(pid: pid_t, with sweep: [pid_t: Set<CGDirectDisplayID>]) -> Set<CGDirectDisplayID> {
        var updated = sweep
        if complete { updated[pid] = displays }
        else { updated[pid, default: []].formUnion(displays) }
        return Self.combined(updated)
    }
}

/// At most one AX task runs at a time. Only the latest waiting request survives.
struct LatestFullScreenQuery<Request> {
    private var running = false
    private var pending: Request?

    mutating func submit(_ request: Request) -> Request? {
        if running {
            pending = request
            return nil
        }
        running = true
        return request
    }

    mutating func clearPending() { pending = nil }

    mutating func complete() -> Request? {
        let next = pending
        pending = nil
        running = next != nil
        return next
    }
}
