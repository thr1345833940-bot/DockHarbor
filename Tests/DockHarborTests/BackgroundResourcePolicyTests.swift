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

@MainActor
@Test func windowInfoCoalescesRapidActivationBurstIntoSingleSettledScan() async throws {
    let windows = WindowService()
    let service = WindowInfoService(windows: windows, startImmediately: false)
    defer { service.stopObserving() }

    let log = LockedScanLog()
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
    for hop in hops {
        frontmost = hop
        service.handleApplicationActivation(activatedPID: hop)
        try await Task.sleep(for: .milliseconds(15))
    }

    // Wait for the single 90ms coalesced scan to complete.
    let deadline = Date().addingTimeInterval(2)
    while service.windows(for: 1004).isEmpty, Date() < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    // Give a brief quiet margin to confirm no secondary retry storm follows.
    try await Task.sleep(for: .milliseconds(150))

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
@Test func windowInfoPreservesUnaffectedPIDResultsWhenAnotherPIDInvalidatesMidScan() async throws {
    let windows = WindowService()
    let service = WindowInfoService(windows: windows, startImmediately: false)
    defer { service.stopObserving() }

    let pidA: pid_t = 2001
    let pidB: pid_t = 2002
    let pidC: pid_t = 2003
    let log = LockedScanLog()
    var frontmost: pid_t = pidB

    service.isTrustedOverride = { true }
    service.trackedAppOverride = { pid in ("App-\(pid)", true) }
    service.frontmostPIDOverride = { frontmost }
    service.processScannerOverride = { pid, includeFocus in
        log.record(pid: pid, includeFocus: includeFocus)
        // Slow down pidB slightly on first scan so an activation arrives mid-flight.
        if pid == pidB && includeFocus {
            Thread.sleep(forTimeInterval: 0.08)
        }
        let ref = DockHarbor.WindowRef(
            pid: pid, title: includeFocus ? "Focused-\(pid)" : "Bg-\(pid)",
            isMinimized: false, isFocused: includeFocus, stableID: 1)
        return ProcessWindowScan(
            refs: [ref], hasDialog: false, fullScreenDisplays: [],
            timedOut: false, elapsed: 0.01, observedElements: UncheckedAXElements(elements: []))
    }

    service.refresh(pids: [pidA, pidB])
    // Mid-scan, user switches from pidB to pidC (invalidating pidB & pidC, NOT pidA!).
    try await Task.sleep(for: .milliseconds(25))
    frontmost = pidC
    service.handleApplicationActivation(activatedPID: pidC)

    let deadline = Date().addingTimeInterval(2)
    while service.windows(for: pidC).isEmpty || service.windows(for: pidB).first?.isFocused != false,
          Date() < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }

    // pidA must only have been scanned ONCE (its in-flight result was preserved, NOT discarded!).
    let scansA = log.snapshot().filter { $0.pid == pidA }.count
    #expect(scansA == 1)
    #expect(service.windows(for: pidA).first?.title == "Bg-\(pidA)")
    #expect(service.windows(for: pidC).first?.isFocused == true)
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
