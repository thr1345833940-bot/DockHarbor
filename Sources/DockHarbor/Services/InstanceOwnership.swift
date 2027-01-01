import AppKit
import Darwin

/// One GUI or offline recovery writer per support directory. Keep the descriptor open
/// until process exit. Never unlink the lock file, as another process may have opened it.
final class InstanceOwnership {
    private let descriptor: Int32

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("instance.lock")
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(fd)
            throw error
        }
        descriptor = fd
    }

    deinit { close(descriptor) }

    @MainActor
    static func otherRunningApplications() -> [NSRunningApplication] {
        // Older DockHarbor releases do not hold instance.lock. Check LaunchServices too.
        NSRunningApplication.runningApplications(
            withBundleIdentifier: "io.github.thr1345833940-bot.DockHarbor"
        ).filter { $0.processIdentifier != getpid() && !$0.isTerminated }
    }

    @MainActor
    static func acquireLiveDirectory() throws -> InstanceOwnership {
        guard otherRunningApplications().isEmpty else { throw POSIXError(.EBUSY) }
        let ownership = try InstanceOwnership(directory: SupportDirectory.url)
        guard otherRunningApplications().isEmpty else { throw POSIXError(.EBUSY) }
        return ownership
    }
}
