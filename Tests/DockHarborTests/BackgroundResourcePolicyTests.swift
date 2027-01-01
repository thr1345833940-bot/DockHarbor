import AppKit
import Foundation
import Testing
@testable import DockHarbor

private final class LockedScanLog: @unchecked Sendable {
    private let lock = NSLock()
    var calls: [(pid: pid_t, includeFocus: Bool)] = []
    var batchStarts = 0

    func record(pid: pid_t, includeFocus: Bool) {
        lock.lock()
        calls.append((pid, includeFocus))
        lock.unlock()
    }

    func snapshot() -> [(pid: pid_t, includeFocus: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

/// A manual clock controls delivery of the actual DispatchWorkItems, including cancellation.
/// Time spent waiting for the worker to finish is independent of simulated debounce time.
@MainActor
private final class RefreshClock {
    private var now: TimeInterval = 0
    private var scheduled: [(deadline: TimeInterval, work: DispatchWorkItem)] = []

    var pendingCount: Int { scheduled.count { !$0.work.isCancelled } }

    func schedule(delay: TimeInterval, work: DispatchWorkItem) {
        scheduled.append((now + delay, work))
    }

    func advance(to time: TimeInterval) {
        now = time
        let due = scheduled.filter { $0.deadline <= now }
        scheduled.removeAll { $0.deadline <= now }
        for entry in due where !entry.work.isCancelled {
            entry.work.perform()
        }
    }
}

@MainActor
@Test func windowInfoCoalescesRapidActivationBurstIntoSingleSettledScan() async throws {
    let windows = WindowService()
    let service = WindowInfoService(windows: windows, startImmediately: false)
    defer { service.stopObserving() }

    let log = LockedScanLog()
    let clock = RefreshClock()
    service.refreshScheduler = clock.schedule
    var frontmost: pid_t = 1001

    service.isTrustedOverride = { true }
    service.trackedAppOverride = { pid in ("App-\(pid)", true) }
    service.frontmostPIDOverride = { frontmost }
    service.processScannerOverride = { pid, includeFocus in
        log.record(pid: pid, includeFocus: includeFocus)
        let ref = DockHarbor.WindowRef(
            pid: pid, title: "Main-\(pid)", isMinimized: false, isFocused: includeFocus, stableID: 1)
        return ProcessWindowScan(
            refs: [ref], hasDialog: false, fullScreenDisplays: [],
            timedOut: false, elapsed: 0.001, observedElements: UncheckedAXElements(elements: []))
    }

    // Simulate rapid Cmd+Tab across 4 apps within 45ms (< 90ms activation debounce).
    let hops: [pid_t] = [1001, 1002, 1003, 1004]
    for (index, hop) in hops.enumerated() {
        clock.advance(to: Double(index) * 0.015)
        frontmost = hop
        service.handleApplicationActivation(activatedPID: hop)
        #expect(clock.pendingCount == 1)
    }

    // All earlier timers have expired or been cancelled. The last one is due at 135ms.
    clock.advance(to: 0.134)
    #expect(log.snapshot().isEmpty)
    #expect(clock.pendingCount == 1)
    clock.advance(to: 0.136)
    #expect(clock.pendingCount == 0)

    // Wait for asynchronous publication, not for the debounce interval.
    let deadline = ContinuousClock.now + .seconds(10)
    while service.windows(for: 1004).isEmpty, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    clock.advance(to: 1)
    #expect(clock.pendingCount == 0)

    let recorded = log.snapshot()
    // Each hopped PID should be scanned AT MOST once in the settled batch (no amplification storm),
    // and only the final active PID (1004) should be scanned with includeFocus == true.
    for hop in hops {
        let countForPID = recorded.filter { $0.pid == hop }.count
        #expect(countForPID == 1, "PID \(hop) scanned \(countForPID) times instead of 1")
    }
    #expect(recorded.first(where: { $0.pid == 1004 })?.includeFocus == true)
    #expect(recorded.first(where: { $0.pid == 1001 })?.includeFocus == false)
    #expect(service.windows(for: 1004).first?.isFocused == true)
}

@MainActor
@Test func windowInfoDefaultSchedulerPublishesActivation() async throws {
    let service = WindowInfoService(windows: WindowService(), startImmediately: false)
    defer { service.stopObserving() }
    let pid: pid_t = 1005
    let log = LockedScanLog()
    service.isTrustedOverride = { true }
    service.trackedAppOverride = { _ in ("App", true) }
    service.frontmostPIDOverride = { pid }
    service.processScannerOverride = { target, includeFocus in
        log.record(pid: target, includeFocus: includeFocus)
        let ref = DockHarbor.WindowRef(pid: target, title: "Main", isMinimized: false,
                                      isFocused: includeFocus, stableID: 1)
        return ProcessWindowScan(refs: [ref], hasDialog: false, fullScreenDisplays: [],
                                 timedOut: false, elapsed: 0.001,
                                 observedElements: UncheckedAXElements(elements: []))
    }

    service.handleApplicationActivation(activatedPID: pid)
    let deadline = ContinuousClock.now + .seconds(10)
    while service.windows(for: pid).isEmpty, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(service.windows(for: pid).first?.isFocused == true)
    #expect(log.snapshot().count == 1)
}

@MainActor
@Test func windowInfoPreservesUnaffectedPIDResultsWhenAnotherPIDInvalidatesMidScan() async throws {
    let windows = WindowService()
    let service = WindowInfoService(windows: windows, startImmediately: false)
    defer { service.stopObserving() }

    let pidA: pid_t = 2001
    let pidB: pid_t = 2002
    let pidC: pid_t = 2003
    let log = LockedScanLog()
    let clock = RefreshClock()
    service.refreshScheduler = clock.schedule
    var frontmost: pid_t = pidB

    service.isTrustedOverride = { true }
    service.trackedAppOverride = { pid in ("App-\(pid)", true) }
    service.frontmostPIDOverride = { frontmost }
    service.processScannerOverride = { pid, includeFocus in
        log.record(pid: pid, includeFocus: includeFocus)
        let ref = DockHarbor.WindowRef(
            pid: pid, title: includeFocus ? "Focused-\(pid)" : "Bg-\(pid)",
            isMinimized: false, isFocused: includeFocus, stableID: 1)
        return ProcessWindowScan(
            refs: [ref], hasDialog: false, fullScreenDisplays: [],
            timedOut: false, elapsed: 0.01, observedElements: UncheckedAXElements(elements: []))
    }

    service.handleApplicationActivation(activatedPID: pidB)
    service.refresh(pids: [pidA, pidB])
    // Switch before the first scan can publish on the main actor, independent of worker timing.
    frontmost = pidC
    service.handleApplicationActivation(activatedPID: pidC)
    clock.advance(to: 0.1)

    let deadline = ContinuousClock.now + .seconds(10)
    while service.windows(for: pidC).isEmpty || service.windows(for: pidB).first?.isFocused != false,
          ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }

    // pidA must only have been scanned ONCE (its in-flight result was preserved, NOT discarded!).
    let scansA = log.snapshot().filter { $0.pid == pidA }.count
    #expect(scansA == 1)
    #expect(service.windows(for: pidA).first?.title == "Bg-\(pidA)")
    #expect(service.windows(for: pidB).first?.isFocused == false)
    #expect(service.windows(for: pidC).first?.isFocused == true)
    #expect(clock.pendingCount == 0)
}

@MainActor
@Test func badgeAndProgressServicesStayIdleWhenConfigFilesDoNotExist() {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("dockharbor-missing-cfg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let persistence = Persistence(directory: dir)
    // Intentionally do NOT seed badges.json or progress.json.
    let badges = BadgeService(persistence: persistence)
    let progress = ProgressService(persistence: persistence)
    defer {
        badges.stop()
        progress.stop()
    }

    #expect(!badges.isPolling)
    #expect(!progress.isPolling)

    badges.isEnabled = false
    progress.isEnabled = false
    #expect(!badges.isPolling)
    #expect(!progress.isPolling)
}

@MainActor
@Test func TH05PartialScanHistory() async throws {
    let windows = WindowService()
    let service = WindowInfoService(windows: windows, startImmediately: false)
    defer {
        service.onChange = nil
        service.stopObserving()
    }

    let pidA: pid_t = 2001
    let pidB: pid_t = 2002
    let pidC: pid_t = 2003
    let log = LockedScanLog()
    let clock = RefreshClock()
    service.refreshScheduler = clock.schedule
    var frontmost: pid_t = pidB

    service.isTrustedOverride = { true }
    service.trackedAppOverride = { pid in ("App-\(pid)", true) }
    service.frontmostPIDOverride = { frontmost }
    service.processScannerOverride = { pid, includeFocus in
        log.record(pid: pid, includeFocus: includeFocus)
        let title = pid == pidA ? "Marker-A" : (includeFocus ? "Focused-\(pid)" : "Bg-\(pid)")
        let ref = DockHarbor.WindowRef(
            pid: pid, title: title, isMinimized: false, isFocused: includeFocus, stableID: 1)
        return ProcessWindowScan(
            refs: [ref], hasDialog: false, fullScreenDisplays: [],
            timedOut: false, elapsed: 0.001, observedElements: UncheckedAXElements(elements: []))
    }

    var frames: [[pid_t: (title: String, focused: Bool)]] = []
    var finished = false
    var continuation: CheckedContinuation<Void, Error>?
    let timeoutWork = DispatchWorkItem {
        MainActor.assumeIsolated {
            guard !finished else { return }
            finished = true
            continuation?.resume(throwing: CancellationError())
            continuation = nil
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeoutWork)
    defer { timeoutWork.cancel() }

    service.onChange = {
        let frame = Dictionary(uniqueKeysWithValues: [pidA, pidB, pidC].compactMap { pid -> (pid_t, (title: String, focused: Bool))? in
            guard let first = service.windows(for: pid).first else { return nil }
            return (pid, (first.title, first.isFocused))
        })
        frames.append(frame)
        if frame[pidC]?.focused == true && frame[pidB]?.focused == false, !finished {
            finished = true
            timeoutWork.cancel()
            continuation?.resume()
            continuation = nil
        }
    }

    service.handleApplicationActivation(activatedPID: pidB)
    service.refresh(pids: [pidA, pidB])
    frontmost = pidC
    service.handleApplicationActivation(activatedPID: pidC)
    clock.advance(to: 0.1)

    if !finished {
        try await withCheckedThrowingContinuation { cont in
            if finished {
                cont.resume()
            } else {
                continuation = cont
            }
        }
    }

    let firstWithA = try #require(frames.first { $0[pidA]?.title == "Marker-A" })
    #expect(firstWithA[pidB]?.focused != true)
    #expect(frames.allSatisfy { $0[pidB]?.focused != true && $0[pidB]?.title != "Focused-\(pidB)" })
    let last = try #require(frames.last)
    #expect(last[pidA]?.title == "Marker-A")
    #expect(last[pidA]?.focused == false)
    #expect(last[pidB]?.focused == false)
    #expect(last[pidC]?.focused == true)
    #expect(log.snapshot().filter { $0.pid == pidA }.count == 1)
    #expect(clock.pendingCount == 0)
}

@MainActor
@Test func TH06FullScanHistory() async throws {
    let service = WindowInfoService(windows: WindowService(), startImmediately: false)
    defer {
        service.onChange = nil
        service.stopObserving()
    }

    let pidA: pid_t = 2001
    let pidB: pid_t = 2002
    let pidC: pid_t = 2003
    let clock = RefreshClock()
    service.refreshScheduler = clock.schedule
    var frontmost: pid_t = pidB

    final class PhaseBox: @unchecked Sendable {
        private let lock = NSLock()
        var seeded = false
        func markSeeded() { lock.lock(); seeded = true; lock.unlock() }
        func isSeeded() -> Bool { lock.lock(); defer { lock.unlock() }; return seeded }
    }
    let phase = PhaseBox()

    service.isTrustedOverride = { true }
    service.trackedAppOverride = { pid in ("App-\(pid)", true) }
    service.frontmostPIDOverride = { frontmost }
    service.processScannerOverride = { pid, includeFocus in
        let title: String
        if !phase.isSeeded() {
            title = "cached-B"
        } else if pid == pidA {
            title = "marker"
        } else if pid == pidB {
            title = includeFocus ? "obsolete" : "fresh-B"
        } else {
            title = "focused-C"
        }
        let ref = DockHarbor.WindowRef(
            pid: pid, title: title, isMinimized: false, isFocused: includeFocus, stableID: 1)
        return ProcessWindowScan(
            refs: [ref], hasDialog: false, fullScreenDisplays: [],
            timedOut: false, elapsed: 0.001, observedElements: UncheckedAXElements(elements: []))
    }

    // Seed lastActivePID = pidB and cache cached-B via a partial refresh.
    var seedDone = false
    var seedCont: CheckedContinuation<Void, Error>?
    let seedTimeout = DispatchWorkItem {
        MainActor.assumeIsolated {
            guard !seedDone else { return }
            seedDone = true
            seedCont?.resume(throwing: CancellationError())
            seedCont = nil
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: seedTimeout)
    defer { seedTimeout.cancel() }

    service.onChange = {
        if service.windows(for: pidB).first?.title == "cached-B", !seedDone {
            seedDone = true
            seedTimeout.cancel()
            seedCont?.resume()
            seedCont = nil
        }
    }
    service.handleApplicationActivation(activatedPID: pidB)
    clock.advance(to: 0.1)
    if !seedDone {
        try await withCheckedThrowingContinuation { cont in
            if seedDone { cont.resume() } else { seedCont = cont }
        }
    }
    #expect(service.windows(for: pidB).first?.title == "cached-B")

    // Now run full sweep [A, B] and interleave activation of C in the same MainActor turn.
    phase.markSeeded()
    service.fullSweepPIDsOverride = { [pidA, pidB] }

    var frames: [[pid_t: (title: String, focused: Bool)]] = []
    var done = false
    var doneCont: CheckedContinuation<Void, Error>?
    let timeout = DispatchWorkItem {
        MainActor.assumeIsolated {
            guard !done else { return }
            done = true
            doneCont?.resume(throwing: CancellationError())
            doneCont = nil
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
    defer { timeout.cancel() }

    service.onChange = {
        let frame = Dictionary(uniqueKeysWithValues: [pidA, pidB, pidC].compactMap { pid -> (pid_t, (title: String, focused: Bool))? in
            guard let first = service.windows(for: pid).first else { return nil }
            return (pid, (first.title, first.isFocused))
        })
        frames.append(frame)
        if frame[pidB]?.title == "fresh-B" && frame[pidC]?.title == "focused-C" && frame[pidC]?.focused == true, !done {
            done = true
            timeout.cancel()
            doneCont?.resume()
            doneCont = nil
        }
    }

    service.refresh()
    frontmost = pidC
    service.handleApplicationActivation(activatedPID: pidC)
    clock.advance(to: 0.3)

    if !done {
        try await withCheckedThrowingContinuation { cont in
            if done { cont.resume() } else { doneCont = cont }
        }
    }

    #expect(frames.count >= 2)
    let firstWithA = try #require(frames.first { $0[pidA]?.title == "marker" })
    #expect(firstWithA[pidB]?.title == "cached-B")
    #expect(frames.allSatisfy { $0[pidB]?.title != "obsolete" })
    let last = try #require(frames.last)
    #expect(last[pidA]?.title == "marker")
    #expect(last[pidB]?.title == "fresh-B")
    #expect(last[pidB]?.focused == false)
    #expect(last[pidC]?.title == "focused-C")
    #expect(last[pidC]?.focused == true)
}
