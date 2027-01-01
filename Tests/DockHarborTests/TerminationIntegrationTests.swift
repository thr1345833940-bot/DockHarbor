import Darwin
import Foundation
import Testing
import DockPrefsKit
@testable import DockHarbor

private func probeExecutable() throws -> URL {
    if let path = ProcessInfo.processInfo.environment["DOCKHARBOR_TEST_EXECUTABLE"] {
        return URL(fileURLWithPath: path)
    }
    var folder = Bundle.main.bundleURL
    for _ in 0..<6 {
        let candidate = folder.appendingPathComponent("DockHarbor")
        if FileManager.default.isExecutableFile(atPath: candidate.path), !candidate.hasDirectoryPath {
            return candidate
        }
        folder.deleteLastPathComponent()
    }
    let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    return try #require([repository.appendingPathComponent(".build/debug/DockHarbor")]
        .first { FileManager.default.isExecutableFile(atPath: $0.path) })
}

private func waitFor(_ predicate: () -> Bool, timeout: TimeInterval) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !predicate(), ProcessInfo.processInfo.systemUptime < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(predicate(), "Timed out after \(timeout) seconds")
}

private final class Probe {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let process = Process()

    init(mode: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        process.executableURL = try probeExecutable()
        process.arguments = ["--termination-probe", directory.path, mode]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func read(_ name: String) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    func ready() async throws {
        try await waitFor({ self.read("ready") != nil }, timeout: 8)
    }

    func send(_ number: Int32) throws {
        try #require(process.isRunning)
        try #require(kill(process.processIdentifier, number) == 0)
    }

    func exited(code: Int32, timeout: TimeInterval) async throws {
        try await waitFor({ !self.process.isRunning }, timeout: timeout)
        #expect(process.terminationReason == .exit)
        #expect(process.terminationStatus == code)
    }

    func assertRestored() throws {
        #expect(read("will") == "restored")
        let backup = try FileBackupStore(url: directory.appendingPathComponent("dock-backup.json")).loadBackup()
        #expect(backup?.cleanlyRestored == true)
        #expect(backup?.autohide == false)
        #expect(backup?.autohideDelay == nil)
    }

    deinit {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite(.serialized)
struct TerminationIntegrationTests {
    @Test(arguments: [SIGTERM, SIGINT, SIGHUP])
    func idleSignals(number: Int32) async throws {
        let probe = try Probe(mode: "idle")
        try await probe.ready()
        try probe.send(number)
        try await probe.exited(code: 0, timeout: 2)
        try probe.assertRestored()
    }

    @Test(arguments: ["queue", "timer"])
    func quitEntryPoints(mode: String) async throws {
        let probe = try Probe(mode: mode)
        try await probe.ready()
        try await probe.exited(code: 0, timeout: 2)
        try probe.assertRestored()
    }

    @Test(arguments: ["job", "pty"])
    func runningChildIsReaped(mode: String) async throws {
        let probe = try Probe(mode: mode)
        try await probe.ready()
        let raw = try #require(probe.read("job-pid"))
        let pid = try #require(Int32(raw))
        #expect(kill(pid, 0) == 0)
        try probe.send(SIGTERM)
        try await probe.exited(code: 0, timeout: 3)
        try probe.assertRestored()
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func activeModalCanQuit() async throws {
        let probe = try Probe(mode: "modal")
        try await probe.ready()
        try probe.send(SIGTERM)
        try await probe.exited(code: 0, timeout: 3)
        try probe.assertRestored()
    }

    @Test func secondSignalEscapesBlockedMainThread() async throws {
        let probe = try Probe(mode: "blocked")
        try await probe.ready()
        try probe.send(SIGTERM)
        try await Task.sleep(for: .milliseconds(150))
        try probe.send(SIGINT)
        try await probe.exited(code: 128 + SIGINT, timeout: 2)
        let backup = try FileBackupStore(url: probe.directory.appendingPathComponent("dock-backup.json")).loadBackup()
        #expect(backup?.cleanlyRestored == false)
        #expect(backup?.autohide == false)
    }

    @Test(arguments: ["stalled", "blocked"])
    func hardDeadlineEscapesMissingCompletion(mode: String) async throws {
        let probe = try Probe(mode: mode)
        try await probe.ready()
        try probe.send(SIGTERM)
        try await probe.exited(code: 124, timeout: 7)
        let backup = try FileBackupStore(url: probe.directory.appendingPathComponent("dock-backup.json")).loadBackup()
        #expect(backup?.cleanlyRestored == (mode == "stalled"))
    }

    @Test func concurrentWriterCannotTakeLock() async throws {
        let probe = try Probe(mode: "idle")
        try await probe.ready()
        #expect(throws: (any Error).self) { try InstanceOwnership(directory: probe.directory) }
        let second = Process()
        second.executableURL = try probeExecutable()
        second.arguments = ["--termination-probe", probe.directory.path, "idle"]
        try second.run()
        defer { if second.isRunning { kill(second.processIdentifier, SIGKILL) } }
        try await waitFor({ !second.isRunning }, timeout: 3)
        #expect(second.terminationStatus == 3)
        try probe.send(SIGTERM)
        try await probe.exited(code: 0, timeout: 2)
        try probe.assertRestored()
        let ownership = try InstanceOwnership(directory: probe.directory)
        withExtendedLifetime(ownership) {}
    }
}
