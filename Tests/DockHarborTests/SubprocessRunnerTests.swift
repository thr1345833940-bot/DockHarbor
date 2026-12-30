import Foundation
import Testing
@testable import DockHarbor

@Suite struct SubprocessRunnerTests {
    @Test func returnsStdoutOnSuccessAndNilOnFailure() {
        let output = SubprocessRunner.run("/bin/sh", ["-c", "printf '42 unread'"], timeout: 2)
        #expect(output == "42 unread")

        let failed = SubprocessRunner.run("/bin/sh", ["-c", "printf '99'; exit 1"], timeout: 2)
        #expect(failed == nil)
    }

    @Test func timeoutKillsTermIgnoringScriptAndStdoutInheritingGrandchildWithoutHanging() {
        let started = ProcessInfo.processInfo.systemUptime
        // Grandchild inherits stdout and parent ignores SIGTERM; must still abort promptly via
        // process-group SIGKILL without blocking on pipe EOF.
        let output = SubprocessRunner.run(
            "/bin/sh",
            ["-c", "trap '' TERM; (sleep 30) & wait"],
            timeout: 0.25)
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        #expect(output == nil)
        #expect(elapsed < 2.0)
    }
}

extension SubprocessRunnerTests {
    @Test func timeoutCleansUpGroupEvenWhenLeaderExitsOnTerm() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("survived")
        let ready = root.appendingPathComponent("ready")
        let output = SubprocessRunner.run("/bin/sh", [
            "-c", "(trap '' TERM; touch \"$1\"; sleep 1; touch \"$2\") & wait",
            "test", ready.path, marker.path
        ], timeout: 0.3)
        #expect(output == nil)
        #expect(FileManager.default.fileExists(atPath: ready.path))
        Thread.sleep(forTimeInterval: 1)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func outputLimitRejectsTruncatedOutput() {
        #expect(SubprocessRunner.run("/bin/sh", ["-c", "printf '12345'"],
                                     timeout: 1, maxOutputBytes: 4) == nil)
        #expect(SubprocessRunner.run("/bin/sh", ["-c", "printf '1234'"],
                                     timeout: 1, maxOutputBytes: 4) == "1234")
    }
}
