import Darwin
import Foundation

struct SpawnedTool {
    var pid: pid_t
    var output: [Int32]
    var input: Int32?
    var isPTY: Bool
}

enum ProcessLaunch {
    static func resolve(_ executable: String, path: String) -> String? {
        let expanded = (executable as NSString).expandingTildeInPath
        let candidates = expanded.hasPrefix("/") ? [expanded] : path.split(separator: ":").compactMap {
            let directory = (String($0) as NSString).expandingTildeInPath
            return directory.hasPrefix("/") ? directory + "/" + expanded : nil
        }
        return candidates.first { candidate in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory)
                && !isDirectory.boolValue && access(candidate, X_OK) == 0
        }
    }

    static func spawn(tool: CLIToolManifest, args: [String], path: String, helper: URL?) throws -> SpawnedTool {
        guard let executable = resolve(tool.executable, path: path) else { throw ToolboxError.executableMissing }
        let isPTY = tool.lifecycle == .pty
        var descriptors: [Int32] = []
        var retained: Set<Int32> = []
        defer { for fd in descriptors where !retained.contains(fd) { close(fd) } }
        func makePipe() throws -> [Int32] {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { throw ToolboxError.spawn(errno) }
            descriptors += fds
            for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            return fds
        }
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        var status = posix_spawn_file_actions_init(&actions)
        guard status == 0 else { throw ToolboxError.spawn(status) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        status = posix_spawnattr_init(&attr)
        guard status == 0 else { throw ToolboxError.spawn(status) }
        defer { posix_spawnattr_destroy(&attr) }
        func check(_ code: Int32) throws {
            if code != 0 { throw ToolboxError.spawn(code) }
        }

        let program: String
        let argv: [String]
        var outputs: [Int32]
        var input: Int32?
        if isPTY {
            guard let helper else { throw ToolboxError.executableMissing }
            var master: Int32 = -1, slave: Int32 = -1
            var size = winsize(ws_row: 24, ws_col: 100, ws_xpixel: 0, ws_ypixel: 0)
            guard openpty(&master, &slave, nil, nil, &size) == 0 else { throw ToolboxError.spawn(errno) }
            descriptors += [master, slave]
            for fd in [master, slave] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            let writer = fcntl(master, F_DUPFD_CLOEXEC, 3)
            guard writer >= 0 else { throw ToolboxError.spawn(errno) }
            descriptors.append(writer)
            for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
                try check(posix_spawn_file_actions_adddup2(&actions, slave, fd))
            }
            program = helper.path
            argv = [program, "--harbor-toolbox-pty-child", executable] + args
            outputs = [master]
            input = writer
        } else {
            let out = try makePipe(), err = try makePipe()
            try check(posix_spawn_file_actions_adddup2(&actions, out[1], STDOUT_FILENO))
            try check(posix_spawn_file_actions_adddup2(&actions, err[1], STDERR_FILENO))
            try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
            try check(posix_spawnattr_setpgroup(&attr, 0))
            program = executable
            argv = [executable] + args
            outputs = [out[0], err[0]]
        }
        for fd in descriptors { try check(posix_spawn_file_actions_addclose(&actions, fd)) }
        var flags = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)
        if !isPTY { flags |= Int16(POSIX_SPAWN_SETPGROUP) }
        var empty = sigset_t()
        sigemptyset(&empty)
        var defaults = sigset_t()
        sigfillset(&defaults)
        try check(posix_spawnattr_setsigmask(&attr, &empty))
        try check(posix_spawnattr_setsigdefault(&attr, &defaults))
        try check(posix_spawnattr_setflags(&attr, flags))
        if let directory = tool.workingDirectory, !directory.isEmpty {
            let expanded = (directory as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            guard expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory),
                  isDirectory.boolValue else { throw ToolboxError.invalidDirectory }
            if #available(macOS 26.0, *) {
                try check(posix_spawn_file_actions_addchdir(&actions, expanded))
            } else {
                try check(posix_spawn_file_actions_addchdir_np(&actions, expanded))
            }
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path
        if isPTY { environment["TERM"] = "dumb" }
        for (key, value) in tool.environment { environment[key] = value }
        var cArgs = argv.map { strdup($0) } + [nil]
        var env = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { cArgs.forEach { free($0) }; env.forEach { free($0) } }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, program, &actions, &attr, &cArgs, &env))
        for fd in outputs + (input.map { [$0] } ?? []) {
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            retained.insert(fd)
        }
        return SpawnedTool(pid: pid, output: outputs, input: input, isPTY: isPTY)
    }
}

/// Executed in a fresh process before AppKit is initialized. Establishes the slave as a real
/// controlling terminal, then replaces the child with the requested executable.
public enum ToolboxPTYChild {
    public static func run(arguments: [String]) -> Never {
        guard let executable = arguments.first, executable.hasPrefix("/") else { exit(64) }
        let fd = dup(STDIN_FILENO)
        guard fd >= 0, login_tty(fd) == 0 else { perror("login_tty"); exit(71) }
        var argv = arguments.map { strdup($0) } + [nil]
        execv(executable, &argv)
        perror("execv")
        exit(127)
    }
}
