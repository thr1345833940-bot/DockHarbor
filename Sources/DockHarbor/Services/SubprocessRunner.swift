import Darwin
import Foundation

/// Runs a short-lived external command off the main thread in its own POSIX process group so a
/// timed-out script (including grandchildren that inherit stdout or ignore `SIGTERM`) can never
/// block a worker thread indefinitely.
enum SubprocessRunner {
    private static let defaultMaxOutputBytes = 1_048_576
    private static let sigtermGrace: TimeInterval = 0.15

    nonisolated static func run(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval,
        maxOutputBytes: Int = defaultMaxOutputBytes
    ) -> String? {
        var outPipe: [Int32] = [0, 0]
        guard pipe(&outPipe) == 0 else { return nil }
        let readFD = outPipe[0]
        let writeFD = outPipe[1]
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&actions, readFD)
        posix_spawn_file_actions_addclose(&actions, writeFD)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Place the child into its own process group (pgid == child pid) atomically before exec
        // so timeout cleanup terminates grandchildren that inherited the stdout pipe.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)

        let argvStrings = [executable] + arguments
        var cArgs = argvStrings.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil { free(ptr) }
        }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable, &actions, &attr, &cArgs, environ)
        close(writeFD)
        guard spawnResult == 0, pid > 0 else {
            close(readFD)
            return nil
        }

        let currentFlags = fcntl(readFD, F_GETFL, 0)
        if currentFlags >= 0 {
            _ = fcntl(readFD, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.01, timeout)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var mustTerminate = false
        var eof = false

        while !eof {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                mustTerminate = true
                break
            }
            var pfd = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
            let waitMs = max(1, min(Int32(ceil(remaining * 1000)), 50))
            let ready = poll(&pfd, 1, waitMs)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { continue }

            while true {
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    mustTerminate = true
                    eof = true
                    break
                }
                let count = read(readFD, &buffer, buffer.count)
                if count > 0 {
                    let allowed = max(0, maxOutputBytes - output.count)
                    if allowed > 0 {
                        output.append(contentsOf: buffer.prefix(min(count, allowed)))
                    }
                    if count > allowed {
                        mustTerminate = true
                        eof = true
                        break
                    }
                } else if count == 0 {
                    eof = true
                    break
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    eof = true
                    break
                }
            }
            if (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                eof = true
            }
        }
        close(readFD)

        var status: Int32 = 0
        if mustTerminate {
            terminateProcessGroup(pid, status: &status)
            return nil
        }

        // Child closed stdout; wait briefly for exit within remaining budget, escalating if needed.
        let exitDeadline = max(deadline, ProcessInfo.processInfo.systemUptime + 0.05)
        var exited = false
        while true {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                exited = true
                break
            }
            if waited < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ProcessInfo.processInfo.systemUptime >= exitDeadline {
                break
            }
            usleep(10_000)
        }

        if !exited {
            terminateProcessGroup(pid, status: &status)
            return nil
        }

        // WIFEXITED(status) && WEXITSTATUS(status) == 0
        let exitedNormally = (status & 0x7f) == 0
        let exitCode = (status >> 8) & 0xff
        guard exitedNormally, exitCode == 0 else { return nil }
        return String(decoding: output, as: UTF8.self)
    }

    nonisolated private static func terminateProcessGroup(_ pid: pid_t, status: inout Int32) {
        _ = kill(-pid, SIGTERM)
        let graceDeadline = ProcessInfo.processInfo.systemUptime + sigtermGrace
        // Keep the leader unreaped until group cleanup finishes. Its PID cannot be reused
        // while it is a zombie, and descendants may survive even after the leader exits.
        while ProcessInfo.processInfo.systemUptime < graceDeadline {
            usleep(15_000)
        }
        _ = kill(-pid, SIGKILL)
        while true {
            let waited = waitpid(pid, &status, 0)
            if waited == pid || (waited < 0 && errno != EINTR) { return }
        }
    }
}
