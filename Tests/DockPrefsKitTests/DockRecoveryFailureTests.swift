import Foundation
import Testing
@testable import DockPrefsKit

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test func backupWriteFailurePreventsAnySuppression() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("not-a-directory")
    try Data().write(to: file)
    let store = InMemoryPreferencesStore(initial: [DockPrefKey.autohide: false])
    let suppressor = DockSuppressor(store: store,
        backups: FileBackupStore(url: file.appendingPathComponent("backup.json")), restartDock: {})
    #expect(throws: (any Error).self) { try suppressor.suppress() }
    #expect(throws: (any Error).self) { try suppressor.park(orientation: "left", tileSize: 12) }
    #expect(store.bool(forKey: DockPrefKey.autohide) == false)
    #expect(store.keys == [DockPrefKey.autohide])
    #expect(store.synchronizeCount == 0)
}

@Test func corruptBackupIsPreserved() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("backup.json")
    let corrupted = Data("{".utf8)
    try corrupted.write(to: file)
    let store = InMemoryPreferencesStore()
    let suppressor = DockSuppressor(store: store, backups: FileBackupStore(url: file), restartDock: {})
    #expect(throws: (any Error).self) { try suppressor.suppress() }
    #expect(throws: (any Error).self) { try suppressor.restore() }
    #expect(try Data(contentsOf: file) == corrupted)
    #expect(store.keys.isEmpty)
}

private final class FailingPreferences: PreferencesStore, @unchecked Sendable {
    let store = InMemoryPreferencesStore(initial: [DockPrefKey.autohide: false])
    private let lock = NSLock()
    private var fails = false
    func setFails(_ value: Bool) { lock.withLock { fails = value } }
    func bool(forKey key: String) -> Bool? { store.bool(forKey: key) }
    func double(forKey key: String) -> Double? { store.double(forKey: key) }
    func string(forKey key: String) -> String? { store.string(forKey: key) }
    func setBool(_ value: Bool?, forKey key: String) { store.setBool(value, forKey: key) }
    func setDouble(_ value: Double?, forKey key: String) { store.setDouble(value, forKey: key) }
    func setString(_ value: String?, forKey key: String) { store.setString(value, forKey: key) }
    func synchronize() -> Bool { lock.withLock { !fails } }
}

@Test func synchronizationFailureKeepsOriginalBackupForRetry() throws {
    let prefs = FailingPreferences()
    let backups = InMemoryBackupStore()
    let suppressor = DockSuppressor(store: prefs, backups: backups, restartDock: {})
    prefs.setFails(true)
    #expect(throws: DockPreferenceError.synchronizationFailed) { try suppressor.suppress() }
    let before = try #require(backups.loadBackup())
    #expect(!before.cleanlyRestored)
    #expect(throws: DockPreferenceError.synchronizationFailed) { try suppressor.restore() }
    #expect(backups.loadBackup() == before)
    prefs.setFails(false)
    #expect(try suppressor.restore())
    #expect(backups.loadBackup()?.cleanlyRestored == true)
    #expect(prefs.bool(forKey: DockPrefKey.autohide) == false)
    #expect(prefs.double(forKey: DockPrefKey.autohideDelay) == nil)
}

private final class FailingCleanBackup: BackupStore, @unchecked Sendable {
    private let storage = InMemoryBackupStore()
    func loadBackup() -> DockPrefsSnapshot? { storage.loadBackup() }
    func saveBackup(_ snapshot: DockPrefsSnapshot?) throws {
        if snapshot?.cleanlyRestored == true { throw CocoaError(.fileWriteNoPermission) }
        storage.saveBackup(snapshot)
    }
}

@Test func failureWritingCleanMarkerRetainsDirtySnapshot() throws {
    let prefs = InMemoryPreferencesStore(initial: [DockPrefKey.autohide: false])
    let backups = FailingCleanBackup()
    let suppressor = DockSuppressor(store: prefs, backups: backups, restartDock: {})
    try suppressor.park(orientation: "left", tileSize: 12)
    #expect(throws: (any Error).self) { try suppressor.restore() }
    #expect(backups.loadBackup()?.cleanlyRestored == false)
    #expect(prefs.bool(forKey: DockPrefKey.autohide) == false)
    #expect(prefs.string(forKey: DockPrefKey.orientation) == nil)
}

@Test func failedDockRestartDoesNotMarkBackupClean() throws {
    let prefs = InMemoryPreferencesStore(initial: [DockPrefKey.autohide: false])
    let backups = InMemoryBackupStore()
    let suppressor = DockSuppressor(store: prefs, backups: backups, restartDock: { throw POSIXError(.EPERM) })
    try suppressor.suppress(restartingDock: false)
    #expect(throws: (any Error).self) { try suppressor.restore() }
    #expect(backups.loadBackup()?.cleanlyRestored == false)
    #expect(try suppressor.restore(restartingDock: false))
}
