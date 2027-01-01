import Foundation

public enum DockPreferenceError: Error {
    case synchronizationFailed
}

/// Hides the system Dock by rewriting `com.apple.dock` and restarting the Dock process.
///
/// Normal termination attempts restoration. Preserve a dirty backup until preferences have
/// synchronized and the Dock restart has been requested, so interrupted work can be retried.
public final class DockSuppressor: @unchecked Sendable {
    private let store: PreferencesStore
    private let backups: BackupStore
    private let restartDock: @Sendable () throws -> Void
    private let lock = NSLock()

    public init(
        store: PreferencesStore = CFPreferencesStore(),
        backups: BackupStore,
        restartDock: @escaping @Sendable () throws -> Void = DockSuppressor.terminateDockProcess
    ) {
        self.store = store
        self.backups = backups
        self.restartDock = restartDock
    }

    // MARK: - State

    /// True when the live preferences currently hold our suppression values.
    public var isSuppressed: Bool {
        store.bool(forKey: DockPrefKey.autohide) == true
            && (store.double(forKey: DockPrefKey.autohideDelay) ?? 0) >= DockSuppressionValues.autohideDelay
            && store.double(forKey: DockPrefKey.autohideTimeModifier) == DockSuppressionValues.autohideTimeModifier
    }

    /// True when something else (System Settings, ⌥⌘D, another utility) has moved our values.
    public func hasDrifted() -> Bool { !isSuppressed }

    /// True when the live preferences hold the Dock parked by `park(orientation:tileSize:)`.
    ///
    /// ⌥⌘D is the likely culprit when this goes false: it turns auto-hide back on, and a hidden Dock
    /// gives up its reservation the next time it re-lays out.
    public func isParked(orientation: String, tileSize: Double) -> Bool {
        store.bool(forKey: DockPrefKey.autohide) == DockParkingValues.autohide
            && store.double(forKey: DockPrefKey.autohideDelay) == DockSuppressionValues.autohideDelay
            && store.double(forKey: DockPrefKey.autohideTimeModifier) == DockSuppressionValues.autohideTimeModifier
            && store.bool(forKey: DockPrefKey.launchAnimation) == DockParkingValues.launchAnimation
            && store.bool(forKey: DockPrefKey.noBouncing) == DockParkingValues.noBouncing
            && store.string(forKey: DockPrefKey.orientation) == orientation
            && store.double(forKey: DockPrefKey.tilesize) == tileSize
    }

    public func currentSnapshot() -> DockPrefsSnapshot {
        DockPrefsSnapshot(
            autohide: store.bool(forKey: DockPrefKey.autohide),
            autohideDelay: store.double(forKey: DockPrefKey.autohideDelay),
            autohideTimeModifier: store.double(forKey: DockPrefKey.autohideTimeModifier),
            orientation: store.string(forKey: DockPrefKey.orientation),
            tilesize: store.double(forKey: DockPrefKey.tilesize),
            launchAnimation: store.bool(forKey: DockPrefKey.launchAnimation),
            noBouncing: store.bool(forKey: DockPrefKey.noBouncing),
            schema: DockPrefsSnapshot.currentSchema
        )
    }

    /// Captured exactly once per suppression episode. Re-entrancy here is what stops a drift repair
    /// from overwriting the user's real settings with our own.
    ///
    /// A dirty backup from before the bounce keys existed is brought up to date first. The version
    /// that wrote it never touched those keys, so their live values are still the user's own — and
    /// this runs before anything here writes them.
    @discardableResult
    private func captureBackupIfNeededLocked() throws -> DockPrefsSnapshot {
        if var existing = try backups.loadBackup(), !existing.cleanlyRestored {
            if !existing.capturesBounceKeys {
                existing.launchAnimation = store.bool(forKey: DockPrefKey.launchAnimation)
                existing.noBouncing = store.bool(forKey: DockPrefKey.noBouncing)
                existing.schema = DockPrefsSnapshot.currentSchema
                try backups.saveBackup(existing)
            }
            return existing
        }
        let backup = cleanedForRestoration(currentSnapshot())
        try backups.saveBackup(backup)
        return backup
    }

    /// Older versions could capture our artificial reveal delay as a user preference. A delay of
    /// 1000 seconds or more is treated as a suppression residue. Only discard a tiny tile when
    /// the matching zero animation modifier also identifies the parking signature.
    private func cleanedForRestoration(_ snapshot: DockPrefsSnapshot) -> DockPrefsSnapshot {
        var result = snapshot
        guard let delay = result.autohideDelay, delay >= DockSuppressionValues.autohideDelay,
              result.autohideTimeModifier == nil ||
                result.autohideTimeModifier == DockSuppressionValues.autohideTimeModifier else {
            return result
        }
        result.autohideDelay = nil
        if result.autohideTimeModifier == DockSuppressionValues.autohideTimeModifier {
            result.autohideTimeModifier = nil
            if let size = result.tilesize, size < 16 { result.tilesize = nil }
        }
        return result
    }

    // MARK: - Reserved-space mode

    /// Pins the Dock, **visible**, to `orientation` at `tileSize`, where the bar covers it.
    ///
    /// Visible is the whole point: see `DockParkingValues` for why a hidden Dock cannot hold a
    /// reservation. A pinned Dock republishes the right size every time it re-lays out, with the
    /// right orientation, and every running app hears about it.
    @discardableResult
    public func park(orientation: String, tileSize: Double, restartingDock: Bool = true) throws -> DockPrefsSnapshot {
        let backup = try lock.withLock {
            let backup = try captureBackupIfNeededLocked()
            store.setString(orientation, forKey: DockPrefKey.orientation)
            store.setDouble(tileSize, forKey: DockPrefKey.tilesize)
            store.setBool(DockParkingValues.autohide, forKey: DockPrefKey.autohide)
            store.setDouble(DockSuppressionValues.autohideDelay, forKey: DockPrefKey.autohideDelay)
            store.setDouble(DockSuppressionValues.autohideTimeModifier, forKey: DockPrefKey.autohideTimeModifier)
            store.setBool(DockParkingValues.launchAnimation, forKey: DockPrefKey.launchAnimation)
            store.setBool(DockParkingValues.noBouncing, forKey: DockPrefKey.noBouncing)
            guard store.synchronize() else { throw DockPreferenceError.synchronizationFailed }
            return backup
        }

        if restartingDock { try restartDock() }
        return backup
    }

    // MARK: - Suppress / restore

    /// Captures a backup (once) and applies the suppression values.
    ///
    /// Re-entrant: calling it while already suppressed re-applies the values but never overwrites the
    /// backup, so a drift-repair cannot destroy the user's original settings.
    @discardableResult
    public func suppress(restartingDock: Bool = true) throws -> DockPrefsSnapshot {
        let backup = try lock.withLock {
            let backup = try captureBackupIfNeededLocked()

            // Switching from parking to hiding must also undo the extra parking-only writes.
            // Keep the same original backup for the entire suppression episode.
            if store.bool(forKey: DockPrefKey.autohide) == false,
               store.double(forKey: DockPrefKey.autohideDelay) == DockSuppressionValues.autohideDelay,
               store.double(forKey: DockPrefKey.autohideTimeModifier) == DockSuppressionValues.autohideTimeModifier {
                let restored = cleanedForRestoration(backup)
                store.setString(restored.orientation, forKey: DockPrefKey.orientation)
                store.setDouble(restored.tilesize, forKey: DockPrefKey.tilesize)
                if backup.capturesBounceKeys {
                    store.setBool(backup.launchAnimation, forKey: DockPrefKey.launchAnimation)
                    store.setBool(backup.noBouncing, forKey: DockPrefKey.noBouncing)
                }
            }
            store.setBool(DockSuppressionValues.autohide, forKey: DockPrefKey.autohide)
            store.setDouble(DockSuppressionValues.autohideDelay, forKey: DockPrefKey.autohideDelay)
            store.setDouble(DockSuppressionValues.autohideTimeModifier, forKey: DockPrefKey.autohideTimeModifier)
            guard store.synchronize() else { throw DockPreferenceError.synchronizationFailed }
            return backup
        }

        if restartingDock { try restartDock() }
        return backup
    }

    /// Writes the user's original values back and marks the backup clean.
    ///
    /// Safe to call when we never suppressed or when we already restored.
    @discardableResult
    public func restore(restartingDock: Bool = true) throws -> Bool {
        try lock.withLock {
            guard let backup = try backups.loadBackup(), !backup.cleanlyRestored else { return false }

            let restored = cleanedForRestoration(backup)
            store.setBool(restored.autohide, forKey: DockPrefKey.autohide)
            store.setDouble(restored.autohideDelay, forKey: DockPrefKey.autohideDelay)
            store.setDouble(restored.autohideTimeModifier, forKey: DockPrefKey.autohideTimeModifier)
            store.setString(restored.orientation, forKey: DockPrefKey.orientation)
            store.setDouble(restored.tilesize, forKey: DockPrefKey.tilesize)
            if restored.capturesBounceKeys {
                store.setBool(restored.launchAnimation, forKey: DockPrefKey.launchAnimation)
                store.setBool(restored.noBouncing, forKey: DockPrefKey.noBouncing)
            }
            guard store.synchronize() else { throw DockPreferenceError.synchronizationFailed }

            // Request reload before marking clean. A failed restart or interrupted restore
            // keeps the original backup available for retry.
            if restartingDock { try restartDock() }
            var done = restored
            done.cleanlyRestored = true
            try backups.saveBackup(done)
            return true
        }
    }

    /// Launch-time recovery. Returns true when it actually restored something.
    ///
    /// - Parameter wantsSuppression: the user's current setting. If they still want the Dock hidden
    ///   we leave it hidden and simply keep the existing backup; otherwise a dirty backup means a
    ///   previous run was `SIGKILL`ed and we owe them their Dock back.
    @discardableResult
    public func recoverIfNeeded(wantsSuppression: Bool) throws -> Bool {
        if wantsSuppression { return false }
        return try restore()
    }

    // MARK: - Dock process

    /// `SIGTERM` rather than a Quit Apple Event: terminating another process owned by the same user
    /// needs no entitlement and no Automation consent, and `launchd` brings the Dock straight back.
    public static let terminateDockProcess: @Sendable () throws -> Void = {
        for pid in try queryDockProcessIDs() {
            if kill(pid, SIGTERM) != 0 && errno != ESRCH {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    static func dockProcessIDs() -> [pid_t] { (try? queryDockProcessIDs()) ?? [] }

    private static func queryDockProcessIDs() throws -> [pid_t] {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&name, 4, nil, &size, nil, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard size > 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&name, 4, &procs, &size, nil, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let actual = size / MemoryLayout<kinfo_proc>.stride
        let uid = getuid()
        var pids: [pid_t] = []
        for i in 0..<min(actual, procs.count) {
            var p = procs[i]
            guard p.kp_eproc.e_ucred.cr_uid == uid else { continue }
            let comm = withUnsafeBytes(of: &p.kp_proc.p_comm) { raw -> String in
                String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            if comm == "Dock" { pids.append(p.kp_proc.p_pid) }
        }
        return pids
    }
}
