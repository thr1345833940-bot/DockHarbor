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
    private var requestGeneration: UInt64 = 0
    /// Displays the window sweep found a full-screen window on. The frontmost check below is
    /// immediate but sees only one app; the sweep sees every app, including one sitting full-screen
    /// on a display the user is not currently looking at.
    private var sweepDisplays: Set<CGDirectDisplayID> = []

    /// The space transition animates for about a second, and AX reports the old geometry until it
    /// settles, so one sample on the notification is not enough.
    private static let spaceChangeDelays: [TimeInterval] = [0.4, 1.1]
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
        for work in pendingResamples { work.cancel() }
        pendingResamples.removeAll(keepingCapacity: true)

        if forSpaceChange {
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
            pendingResamples.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.activationDebounce, execute: work)
        }
    }

    /// Only the frontmost app is examined. An app sitting full-screen on a second display while the
    /// user works elsewhere is not detected — acceptable, since the bar on that display is not in
    /// anyone's way at that moment.
    func setSweepDisplays(_ displays: Set<CGDirectDisplayID>) {
        guard sweepDisplays != displays else { return }
        sweepDisplays = displays
        refresh()
    }

    func refresh() {
        let generation = requestGeneration &+ 1
        requestGeneration = generation
        guard let frontmost = NSWorkspace.shared.frontmostApplication, windows.isTrusted else {
            applyDetected(sweepDisplays)
            return
        }
        let pid = frontmost.processIdentifier
        let displayBounds: [(CGDirectDisplayID, CGRect)] = NSScreen.screens.compactMap { screen in
            guard let id = ScreenMetrics.displayID(of: screen) else { return nil }
            return (id, CGDisplayBounds(id))
        }
        queryQueue.async { [weak self] in
            let verdict = WindowService.focusedWindowFullScreenOffMain(
                pid: pid, displayBounds: displayBounds)
            Task { @MainActor [weak self] in
                guard let self, self.requestGeneration == generation else { return }
                var detected = self.sweepDisplays
                if let verdict, verdict.isFullScreen {
                    detected.insert(verdict.display)
                }
                self.applyDetected(detected)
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
