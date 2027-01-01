import Darwin
import Foundation

public enum ToolProcessState: String, Sendable {
    case stopped, starting, running, ready, stopping, completed, crashed, failed, orphaned
    public var active: Bool { [.starting, .running, .ready, .stopping, .orphaned].contains(self) }
}

public struct ToolProcessSnapshot: Sendable {
    public var manifest: CLIToolManifest
    public var state: ToolProcessState
    public var pid: pid_t?
    public var startedAt: Date?
    public var exitCode: Int32?
    public var log: String
    public var stdout: String
    public var message: String?
    public var runID: UUID? = nil
}

private struct ProcessLease: Codable, Sendable {
    var manifest: CLIToolManifest
    var pid: pid_t
    var startSeconds: UInt64
    var startMicros: UInt64

    static func read(_ pid: pid_t, manifest: CLIToolManifest) -> Self? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid() else { return nil }
        var summary = manifest
        summary.args = []
        summary.environment = [:]
        summary.parameters = []
        return Self(manifest: summary, pid: pid, startSeconds: info.pbi_start_tvsec,
                    startMicros: info.pbi_start_tvusec)
    }

    var matches: Bool {
        guard let actual = Self.read(pid, manifest: manifest) else { return false }
        return actual.startSeconds == startSeconds && actual.startMicros == startMicros
    }
}

/// All mutable process state and file descriptors belong to one serial queue. The UI only requests
/// snapshots and receives state-change notifications; child output never publishes per-line events.
public final class ManagedProcessEngine: @unchecked Sendable {
    private struct RestartPlan: Sendable {
        let tool: CLIToolManifest
        let args: [String]
        let path: String
    }
    private final class Job: @unchecked Sendable {
        let tool: CLIToolManifest
        let args: [String]
        let path: String
        let spawned: SpawnedTool
        var readSources: [Int32: DispatchSourceRead] = [:]
        var processSource: DispatchSourceProcess?
        var input: Int32?
        var pendingInput = Data()
        var writeSource: DispatchSourceWrite?
        var log = BoundedLog()
        var stdout = BoundedLog()
        var matchTail = Data()
        var state: ToolProcessState
        var message: String?
        let startedAt = Date()
        let runID = UUID()
        var cleanup = false
        var killSent = false
        var killDeadline: TimeInterval = 0
        var stopRequested = false
        var timedOut = false
        var restartPlan: RestartPlan?
        var attempts: [Date]
        init(tool: CLIToolManifest, args: [String], path: String, spawned: SpawnedTool, attempts: [Date]) {
            self.tool = tool; self.args = args; self.path = path; self.spawned = spawned
            self.input = spawned.input; self.attempts = attempts
            state = tool.readyPattern?.isEmpty == false && tool.lifecycle != .oneshot ? .starting : .running
        }
        func snapshot(includeLog: Bool) -> ToolProcessSnapshot {
            ToolProcessSnapshot(manifest: tool, state: state, pid: spawned.pid, startedAt: startedAt,
                                log: includeLog ? log.text : "", stdout: includeLog ? stdout.text : "", message: message, runID: runID)
        }
    }

    private let queue = DispatchQueue(label: "com.dockharbor.toolbox.processes", qos: .utility)
    private let leaseDirectory: URL
    private let helper: URL?
    private let changed: @Sendable () -> Void
    private let restartDelay: @Sendable (TimeInterval) -> TimeInterval
    private var jobs: [String: Job] = [:]
    private var finished: [String: ToolProcessSnapshot] = [:]
    private var restartTokens: [String: UUID] = [:]
    private var orphans: [String: ProcessLease] = [:]
    private var orphanSources: [String: DispatchSourceProcess] = [:]
    private var closing = false
    private var shutdownCallbacks: [@Sendable () -> Void] = []

    public convenience init(runtimeDirectory: URL, ptyHelper: URL?, onChange: @escaping @Sendable () -> Void = {}) {
        self.init(runtimeDirectory: runtimeDirectory, ptyHelper: ptyHelper, onChange: onChange, restartDelay: { $0 })
    }

    init(runtimeDirectory: URL, ptyHelper: URL?, onChange: @escaping @Sendable () -> Void = {},
         restartDelay: @escaping @Sendable (TimeInterval) -> TimeInterval) {
        leaseDirectory = runtimeDirectory
        helper = ptyHelper
        changed = onChange
        self.restartDelay = restartDelay
        try? FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
        queue.async { self.loadOrphans() }
    }

    public func start(_ tool: CLIToolManifest, arguments: [String], path: String) {
        queue.async { self.launch(tool, arguments, path, attempts: []) }
    }

    private func launch(_ tool: CLIToolManifest, _ args: [String], _ path: String, attempts: [Date]) {
        guard !closing, jobs[tool.id] == nil, orphans[tool.id] == nil else { return }
        restartTokens.removeValue(forKey: tool.id)
        do {
            try tool.validate()
            guard args.allSatisfy({ !$0.contains("\0") }) else { throw ToolboxError.invalidManifest }
            let spawned = try ProcessLaunch.spawn(tool: tool, args: args, path: path, helper: helper)
            let job = Job(tool: tool, args: args, path: path, spawned: spawned, attempts: attempts)
            jobs[tool.id] = job
            finished.removeValue(forKey: tool.id)
            if let lease = ProcessLease.read(spawned.pid, manifest: tool) { save(lease) }
            for (index, fd) in spawned.output.enumerated() {
                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                source.setEventHandler { [weak self, weak job] in
                    guard let self, let job else { return }
                    self.drain(job, fd: fd, stdout: index == 0)
                }
                source.setCancelHandler { close(fd) }
                job.readSources[fd] = source
                source.resume()
            }
            let source = DispatchSource.makeProcessSource(identifier: spawned.pid, eventMask: .exit, queue: queue)
            source.setEventHandler { [weak self, weak job] in
                guard let self, let job else { return }
                self.exited(job)
            }
            job.processSource = source
            source.resume()
            changed()
            // Catch an exit that raced DispatchSource registration without reaping its group leader.
            if hasExited(spawned.pid) { exited(job) }
            if job.state == .starting {
                queue.asyncAfter(deadline: .now() + tool.timeout) { [weak self, weak job] in
                    guard let self, let job, self.jobs[tool.id] === job, job.state == .starting, !job.cleanup else { return }
                    job.state = .running
                    job.message = String(localized: "Ready message not observed")
                    self.changed()
                }
            }
            if tool.lifecycle == .oneshot {
                queue.asyncAfter(deadline: .now() + tool.timeout) { [weak self, weak job] in
                    guard let self, let job, self.jobs[tool.id] === job, !job.cleanup else { return }
                    job.timedOut = true
                    self.beginCleanup(job)
                }
            }
        } catch {
            finished[tool.id] = ToolProcessSnapshot(manifest: tool, state: .failed, log: "", stdout: "",
                                                    message: error.localizedDescription, runID: UUID())
            changed()
        }
    }

    private func hasExited(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }

    private func drain(_ job: Job, fd: Int32, stdout: Bool) {
        guard job.readSources[fd] != nil else { return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        // Bound each callback so a noisy process cannot delay stop or other tools.
        for _ in 0..<16 {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                let data = Data(buffer.prefix(count))
                job.log.append(data)
                if stdout && job.tool.lifecycle == .oneshot { job.stdout.append(data) }
                if job.tool.lifecycle != .oneshot, (job.state == .starting || job.state == .running), let pattern = job.tool.readyPattern, !pattern.isEmpty {
                    job.matchTail.append(data)
                    if job.matchTail.range(of: Data(pattern.utf8)) != nil {
                        job.state = .ready
                        job.message = nil
                        changed()
                    }
                    job.matchTail = Data(job.matchTail.suffix(max(0, pattern.utf8.count - 1)))
                }
            } else {
                if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                    job.readSources.removeValue(forKey: fd)?.cancel()
                }
                break
            }
        }
    }

    private func signal(_ job: Job, _ signal: Int32) {
        let pid = job.spawned.pid
        // The unreaped child reserves this PID even after its own exit. Darwin may return
        // ESRCH from getpgid for a zombie while descendants still belong to the group.
        // Always signal the group first; a PTY child starting setsid may not have one yet.
        if kill(-pid, signal) != 0 { _ = kill(pid, signal) }
    }

    private func exited(_ job: Job) {
        guard jobs[job.tool.id] === job else { return }
        if job.killSent { finalize(job) }
        else { beginCleanup(job) }
    }

    private func beginCleanup(_ job: Job) {
        guard !job.cleanup else { return }
        job.cleanup = true
        if job.stopRequested || job.timedOut { job.state = .stopping; changed() }
        job.writeSource?.cancel()
        job.writeSource = nil
        job.pendingInput.removeAll()
        if let fd = job.input { close(fd); job.input = nil }
        signal(job, SIGTERM)
        // Do not reap before group cleanup: otherwise its PID could be reused.
        queue.asyncAfter(deadline: .now() + (job.stopRequested && job.tool.lifecycle != .oneshot ? 0.75 : 0.25)) { [weak self, weak job] in
            guard let self, let job, self.jobs[job.tool.id] === job else { return }
            self.signal(job, SIGKILL)
            job.killSent = true
            job.killDeadline = ProcessInfo.processInfo.systemUptime + 2
            self.finalize(job)
        }
    }

    private func finalize(_ job: Job) {
        guard jobs[job.tool.id] === job, job.killSent else { return }
        var status: Int32 = 0
        let waited = waitpid(job.spawned.pid, &status, WNOHANG)
        let stillWaiting = waited == 0 || (waited < 0 && errno == EINTR)
        if stillWaiting {
            if !closing || ProcessInfo.processInfo.systemUptime < job.killDeadline {
                queue.asyncAfter(deadline: .now() + 0.05) { [weak self, weak job] in
                    if let self, let job { self.finalize(job) }
                }
                return
            }
            // A stuck kernel operation may delay SIGKILL. Never hold app termination indefinitely;
            // leave the identity lease for next-launch recovery instead of pretending it was reaped.
        }
        for (index, fd) in job.spawned.output.enumerated() {
            drain(job, fd: fd, stdout: index == 0)
        }
        job.readSources.values.forEach { $0.cancel() }
        job.readSources.removeAll()
        job.processSource?.cancel()
        let normal = waited > 0 && status & 0x7f == 0
        let code = normal ? (status >> 8) & 0xff : (waited > 0 ? 128 + (status & 0x7f) : -1)
        var result = job.snapshot(includeLog: true)
        result.pid = nil
        result.exitCode = code
        result.state = job.stopRequested ? .stopped : (code == 0 && !job.timedOut ? .completed : .crashed)
        if job.timedOut { result.message = String(localized: "Command timed out") }
        jobs.removeValue(forKey: job.tool.id)
        if !stillWaiting { try? FileManager.default.removeItem(at: leaseURL(job.tool.id)) }
        finished[job.tool.id] = result
        if !closing && (job.restartPlan != nil || (!job.stopRequested && code != 0
                    && job.tool.lifecycle != .oneshot && job.tool.restartPolicy == .onFailure)) {
            scheduleRestart(job)
        }
        changed()
        checkShutdown()
    }

    private func scheduleRestart(_ job: Job) {
        var attempts = job.attempts.filter { Date().timeIntervalSince($0) < 60 }
        if job.restartPlan == nil {
            attempts.append(Date())
            guard attempts.count < 3 else { return }
        } else { attempts = [] }
        let token = UUID(), id = job.tool.id
        restartTokens[id] = token
        let history = attempts
        let plan = job.restartPlan ?? RestartPlan(tool: job.tool, args: job.args, path: job.path)
        finished[id]?.state = .starting
        let delay = job.restartPlan != nil ? 0 : restartDelay(pow(2, Double(history.count)))
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.restartTokens[id] == token else { return }
            self.launch(plan.tool, plan.args, plan.path, attempts: history)
        }
    }

    public func stop(_ id: String) {
        queue.async {
            if self.restartTokens.removeValue(forKey: id) != nil {
                self.finished[id]?.state = .stopped
                self.changed()
            }
            if let job = self.jobs[id] {
                job.stopRequested = true
                job.restartPlan = nil
                self.beginCleanup(job)
            } else if let lease = self.orphans[id] { self.stopOrphan(lease) }
        }
    }

    public func restart(_ tool: CLIToolManifest, arguments: [String], path: String) {
        queue.async {
            guard let job = self.jobs[tool.id] else {
                self.launch(tool, arguments, path, attempts: [])
                return
            }
            job.stopRequested = true
            job.restartPlan = RestartPlan(tool: tool, args: arguments, path: path)
            self.beginCleanup(job)
        }
    }

    public func send(_ text: String, to id: String) {
        queue.async {
            guard let job = self.jobs[id], job.input != nil, !job.cleanup else { return }
            let data = Data(text.utf8)
            guard data.count <= 4096, job.pendingInput.count + data.count <= 64 * 1024 else {
                job.log.append(Data("\n[Input buffer full]\n".utf8))
                return
            }
            job.pendingInput.append(data)
            self.drainInput(job)
        }
    }

    private func drainInput(_ job: Job) {
        guard let fd = job.input, !job.cleanup else { return }
        while !job.pendingInput.isEmpty {
            let count = job.pendingInput.withUnsafeBytes { bytes in
                write(fd, bytes.baseAddress, bytes.count)
            }
            if count > 0 { job.pendingInput.removeFirst(count); continue }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                if job.writeSource == nil {
                    // The source owns a duplicate descriptor, so cancellation never races
                    // closure of the actual input descriptor.
                    let watchFD = fcntl(fd, F_DUPFD_CLOEXEC, 3)
                    if watchFD >= 0 {
                        let source = DispatchSource.makeWriteSource(fileDescriptor: watchFD, queue: queue)
                        source.setEventHandler { [weak self, weak job] in
                            if let self, let job { self.drainInput(job) }
                        }
                        source.setCancelHandler { close(watchFD) }
                        job.writeSource = source
                        source.resume()
                    }
                }
                if job.writeSource != nil { return }
            }
            job.pendingInput.removeAll()
            job.log.append(Data("\n[Input delivery failed]\n".utf8))
            break
        }
        job.writeSource?.cancel()
        job.writeSource = nil
    }

    public func interrupt(_ id: String) {
        queue.async {
            guard let job = self.jobs[id], job.spawned.isPTY, !job.cleanup, job.input != nil else { return }
            // The PTY line discipline sends VINTR to the actual foreground group (or delivers
            // the byte to a raw-mode client), exactly as a physical Ctrl+C would.
            job.pendingInput = Data([3])
            self.drainInput(job)
        }
    }

    public func forget(_ id: String) {
        queue.async {
            guard self.jobs[id] == nil, self.orphans[id] == nil else { return }
            self.restartTokens.removeValue(forKey: id)
            self.finished.removeValue(forKey: id)
            self.changed()
        }
    }

    public func clearLog(_ id: String) {
        queue.async {
            self.jobs[id]?.log.clear()
            self.finished[id]?.log = ""
        }
    }

    private func snapshotValues(logFor id: String?) -> [String: ToolProcessSnapshot] {
        var result = finished.mapValues { value in
            var copy = value
            if value.manifest.id != id {
                copy.log = ""
                if value.manifest.outputMode != .clipboard && value.manifest.id != "__dockharbor_path_sync" {
                    copy.stdout = ""
                }
            }
            return copy
        }
        for (key, job) in jobs { result[key] = job.snapshot(includeLog: key == id) }
        for (key, lease) in orphans {
            result[key] = ToolProcessSnapshot(manifest: lease.manifest, state: .orphaned, pid: lease.pid,
                                              log: "", stdout: "")
        }
        return result
    }

    public func snapshots(logFor id: String? = nil) -> [String: ToolProcessSnapshot] {
        queue.sync { snapshotValues(logFor: id) }
    }

    /// UI updates must never wait on the spawn/filesystem queue.
    public func requestSnapshots(logFor id: String?, completion: @escaping @Sendable ([String: ToolProcessSnapshot]) -> Void) {
        queue.async { completion(self.snapshotValues(logFor: id)) }
    }

    /// Final stdout for oneshot output actions.
    public func result(_ id: String) -> ToolProcessSnapshot? { queue.sync { finished[id] } }

    public func shutdown(completion: @escaping @Sendable () -> Void) {
        queue.async {
            self.closing = true
            self.restartTokens.removeAll()
            self.shutdownCallbacks.append(completion)
            for job in self.jobs.values {
                job.stopRequested = true
                job.restartPlan = nil
                self.beginCleanup(job)
            }
            self.checkShutdown()
        }
    }

    private func checkShutdown() {
        guard closing, jobs.isEmpty else { return }
        let callbacks = shutdownCallbacks
        shutdownCallbacks.removeAll()
        callbacks.forEach { $0() }
    }

    private func leaseURL(_ id: String) -> URL { leaseDirectory.appendingPathComponent(id + ".json") }
    private func save(_ lease: ProcessLease) {
        let url = leaseURL(lease.manifest.id)
        try? JSONEncoder().encode(lease).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    private func loadOrphans() {
        for url in (try? FileManager.default.contentsOfDirectory(at: leaseDirectory, includingPropertiesForKeys: nil)) ?? [] {
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let lease = try? JSONDecoder().decode(ProcessLease.self, from: data),
                  CLIToolManifest.validID(lease.manifest.id), url == leaseURL(lease.manifest.id) else { continue }
            if lease.matches {
                let id = lease.manifest.id
                orphans[id] = lease
                let source = DispatchSource.makeProcessSource(identifier: lease.pid, eventMask: .exit, queue: queue)
                source.setEventHandler { [weak self] in self?.forgetOrphan(id) }
                orphanSources[id] = source
                source.resume()
                if !lease.matches { forgetOrphan(id) }
            }
            else { try? FileManager.default.removeItem(at: url) }
        }
        changed()
    }
    private func forgetOrphan(_ id: String) {
        orphans.removeValue(forKey: id)
        orphanSources.removeValue(forKey: id)?.cancel()
        try? FileManager.default.removeItem(at: leaseURL(id))
        changed()
    }

    private func stopOrphan(_ lease: ProcessLease) {
        let id = lease.manifest.id
        guard lease.matches, getpgid(lease.pid) == lease.pid else {
            forgetOrphan(id)
            return
        }
        _ = kill(-lease.pid, SIGTERM)
        queue.asyncAfter(deadline: .now() + 0.25) {
            if lease.matches, getpgid(lease.pid) == lease.pid { _ = kill(-lease.pid, SIGKILL) }
            // Do not erase a newer lease if the old process exited and the tool was restarted.
            if self.orphans[id]?.pid == lease.pid { self.forgetOrphan(id) }
        }
    }
}
