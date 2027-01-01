import AppKit
import Darwin

/// The signal sources and deadline must remain runnable while AppKit is in a nested
/// event loop or the main thread is blocked in synchronous I/O.
final class TerminationDeadline: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.dockharbor.termination", qos: .userInitiated)
    private var sources: [DispatchSourceSignal] = []
    private var armed = false
    private var receivedSignal = false
    private var phase = "waiting for the main run loop"

    func install(request: @escaping @Sendable () -> Void) {
        for number in [SIGTERM, SIGINT, SIGHUP] {
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [self, weak source] in
                let count = source?.data ?? 1
                if receivedSignal || count > 1 {
                    // Avoid atexit and Foundation locks on this emergency path. A dirty
                    // Dock backup and process leases remain available for offline recovery.
                    _exit(128 + number)
                }
                receivedSignal = true
                armOnQueue()
                request()
            }
            signal(number, SIG_IGN)
            sources.append(source)
            source.resume()
        }
    }

    func arm() {
        queue.async { self.armOnQueue() }
    }

    func notePhase(_ phase: String) {
        queue.async { self.phase = phase }
    }

    private func armOnQueue() {
        guard !armed else { return }
        armed = true
        queue.asyncAfter(deadline: .now() + 3) { [self] in
            let currentPhase = phase
            // Diagnostic I/O must never hold up the emergency deadline.
            DispatchQueue.global(qos: .utility).async {
                NSLog("DockHarbor: shutdown exceeded 3 seconds (%@)", currentPhase)
            }
        }
        queue.asyncAfter(deadline: .now() + 5) {
            _exit(124)
        }
    }

}

/// AppKit waits in modalPanel mode after terminateLater. Scheduling on MainActor from
/// a main-queue termination callback can deadlock because that queue is still occupied.
@MainActor
final class TerminationCoordinator {
    private enum State { case running, shuttingDown, ready }
    private var state = State.running
    private var awaitingReply = false
    private let deadline = TerminationDeadline()

    var isTerminating: Bool { state != .running }

    nonisolated private static func onMainRunLoop(_ action: @escaping @MainActor @Sendable () -> Void) {
        let loop = CFRunLoopGetMain()
        let modes = [RunLoop.Mode.common.rawValue, RunLoop.Mode.modalPanel.rawValue,
                     RunLoop.Mode.eventTracking.rawValue] as CFArray
        CFRunLoopPerformBlock(loop, modes) {
            MainActor.assumeIsolated { action() }
        }
        CFRunLoopWakeUp(loop)
    }

    func installSignals(request: @escaping @MainActor @Sendable () -> Void) {
        deadline.install { Self.onMainRunLoop(request) }
    }

    func begin(shutdown: (@escaping @Sendable () -> Void) -> Void) {
        guard state == .running else { return }
        state = .shuttingDown
        deadline.arm()
        deadline.notePhase("preparing shutdown")
        shutdown { [weak self] in
            Self.onMainRunLoop { self?.completed() }
        }
        if state == .shuttingDown { deadline.notePhase("waiting for background shutdown") }
    }

    func reply() -> NSApplication.TerminateReply {
        if state == .ready { return .terminateNow }
        awaitingReply = true
        return .terminateLater
    }

    func willTerminate() {
        deadline.notePhase("final application cleanup")
    }

    private func completed() {
        guard state == .shuttingDown else { return }
        state = .ready
        deadline.notePhase("waiting for AppKit termination")
        if awaitingReply {
            awaitingReply = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }
}
