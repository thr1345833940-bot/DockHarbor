import AppKit
import DockPrefsKit

/// Owns the system Dock's fate for the lifetime of the process.
///
/// Graceful quit restores the Dock. A dirty backup survives forced termination for recovery.
@MainActor
final class SystemDockController {
    private let suppressor: DockSuppressor
    private var watchdog: Poll?
    private var lastRepair: Date = .distantPast
    private var lastRequest: Request?

    var onDockRestart: (() -> Void)?

    private(set) var isEnabled = false
    private(set) var isTerminating = false

    /// What the bar wants from the system Dock. Compared as a whole so a change to any part
    /// re-applies, and so the watchdog can repeat the exact same request.
    struct Request: Equatable {
        var enabled: Bool
        var reserveSpace: Bool
        var edge: BarEdge
        var thickness: CGFloat

        var tileSize: Double { DockReservation.tileSize(forReservedThickness: Double(thickness)) }
    }

    convenience init(backupURL: URL) {
        self.init(suppressor: DockSuppressor(backups: FileBackupStore(url: backupURL)))
    }

    init(suppressor: DockSuppressor) {
        self.suppressor = suppressor
    }

    /// Launch-time recovery, before we do anything else.
    func recoverIfNeeded(wantsSuppression: Bool) {
        do {
            if try suppressor.recoverIfNeeded(wantsSuppression: wantsSuppression) {
                NSLog("DockHarbor: restored the system Dock after an unclean exit")
            }
        } catch {
            NSLog("DockHarbor: Dock recovery failed: %@", error.localizedDescription)
        }
    }

    func apply(_ request: Request) {
        guard !isTerminating, request != lastRequest else { return }
        guard request.enabled else {
            if restoreNow() { lastRequest = request }
            return
        }

        do {
            if request.reserveSpace {
                try suppressor.park(orientation: request.edge.dockOrientation, tileSize: request.tileSize)
            } else {
                try suppressor.suppress()
            }
            lastRequest = request
            isEnabled = true
            onDockRestart?()
            startWatchdog()
        } catch {
            NSLog("DockHarbor: cannot apply Dock preferences: %@", error.localizedDescription)
            // A failed synchronization may have changed some preferences. Preserve the
            // backup and attempt rollback before advertising that the Dock is suppressed.
            restoreNow()
        }
    }

    /// Check immediately after wake even if a repair ran before sleep.
    func checkAfterWake() {
        repairIfDrifted(bypassCooldown: true)
    }

    /// Explicit rescue from the status menu, and the path taken on quit.
    @discardableResult
    func restoreNow() -> Bool {
        stopWatchdog()
        isEnabled = false
        lastRequest = nil
        do {
            try suppressor.restore()
            return true
        } catch {
            NSLog("DockHarbor: Dock restore failed: %@", error.localizedDescription)
            return false
        }
    }

    func beginTermination() {
        isTerminating = true
        stopWatchdog()
    }

    // MARK: - Watchdog

    /// System Settings, ⌥⌘D, or another utility can put the Dock back while we are running.
    ///
    /// Repairs are rate-limited: re-applying the preferences restarts the Dock, and something
    /// fighting us must not turn into a Dock-restart loop.
    private func startWatchdog() {
        stopWatchdog()
        watchdog = Poll(every: 5, tolerance: 2) { [weak self] in self?.repairIfDrifted() }
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    /// Drift is judged against the mode asked for: a parked Dock is *meant* to have auto-hide off,
    /// so the hidden-mode test would read it as drifted on every tick.
    private func hasDrifted(from request: Request) -> Bool {
        request.reserveSpace
            ? !suppressor.isParked(orientation: request.edge.dockOrientation, tileSize: request.tileSize)
            : suppressor.hasDrifted()
    }

    private func repairIfDrifted(bypassCooldown: Bool = false) {
        guard !isTerminating, isEnabled, let request = lastRequest, hasDrifted(from: request) else { return }
        guard bypassCooldown || Date().timeIntervalSince(lastRepair) > 30 else { return }
        lastRepair = Date()
        // Re-run the whole request: in reserved-space mode the orientation and tile size matter as
        // much as auto-hide, and something that reset one probably reset the others.
        lastRequest = nil
        apply(request)
        NSLog("DockHarbor: Dock preferences drifted; re-applied")
    }

}
