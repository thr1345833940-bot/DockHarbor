import Foundation
import Testing
import CoreGraphics
import os
@testable import HarborToolboxKit

private func tempDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("harbor-toolbox-" + UUID().uuidString)
}

private func waitFor(_ engine: ManagedProcessEngine, id: String, _ predicate: (ToolProcessSnapshot) -> Bool) async throws -> ToolProcessSnapshot {
    let deadline = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < deadline {
        if let snapshot = engine.snapshots(logFor: id)[id], predicate(snapshot) { return snapshot }
        try await Task.sleep(for: .milliseconds(20))
    }
    let snapshot = try #require(engine.snapshots(logFor: id)[id], "Tool did not publish state")
    try #require(predicate(snapshot), "Timed out waiting for tool state: \(snapshot.state)")
    return snapshot
}

@Test func manifestDefaultsAndArgumentBoundaries() throws {
    let data = Data(#"{"id":"rclone-rcd","title":"Rclone","executable":"rclone","lifecycle":"service","args":["rcd","--rc-addr","127.0.0.1:5572"]}"#.utf8)
    var manifest = try JSONDecoder().decode(CLIToolManifest.self, from: data)
    #expect(manifest.persistence == "tiedToApp")
    #expect(manifest.restartPolicy == .never)
    manifest.parameters = [.init(id: "text", title: "Input", kind: .text, argument: "--value")]
    #expect(manifest.arguments(values: ["text": "a b; echo x"]).suffix(2) == ["--value", "a b; echo x"])
    manifest.id = "../escape"
    #expect(throws: (any Error).self) { try manifest.validate() }
}

@Test func boundedLogRetainsRecentLinesAndBytes() {
    var log = BoundedLog(byteLimit: 32, lineLimit: 3)
    log.append(Data("one\ntwo\nthree\nfour\nfive\n".utf8))
    #expect(log.text == "three\nfour\nfive\n")
    log.append(Data(String(repeating: "x", count: 100).utf8))
    #expect(log.bytes.count == 32)
}

struct TH04ScrollCase: Sendable, CustomTestStringConvertible {
    let label: String
    let continuous: Int64
    let reverseVertical: Bool
    let reverseHorizontal: Bool
    let expectNegateY: Bool
    let expectNegateX: Bool
    var testDescription: String { label }
}

@Test(arguments: [
    TH04ScrollCase(label: "discrete-both", continuous: 0, reverseVertical: true, reverseHorizontal: true, expectNegateY: true, expectNegateX: true),
    TH04ScrollCase(label: "discrete-vertical-only", continuous: 0, reverseVertical: true, reverseHorizontal: false, expectNegateY: true, expectNegateX: false),
    TH04ScrollCase(label: "continuous-both", continuous: 1, reverseVertical: true, reverseHorizontal: true, expectNegateY: false, expectNegateX: false),
    TH04ScrollCase(label: "discrete-disabled", continuous: 0, reverseVertical: false, reverseHorizontal: true, expectNegateY: false, expectNegateX: false),
])
func TH04ScrollFields(_ row: TH04ScrollCase) throws {
    let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 3, wheel2: -2, wheel3: 0))
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: row.continuous)
    let deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
    let fixedY = event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1)
    let pointY = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
    let deltaX = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
    let fixedX = event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2)
    let pointX = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)

    let session = InputInterceptHub.Session(
        options: .init(reverseVertical: row.reverseVertical, reverseHorizontal: row.reverseHorizontal),
        failed: {},
        expired: {})
    let returned = try #require(session.handle(.scrollWheel, event))
    #expect(returned.takeUnretainedValue() === event)

    let signY: Int64 = row.expectNegateY ? -1 : 1
    let signX: Int64 = row.expectNegateX ? -1 : 1
    #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == deltaY * signY)
    #expect(event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1) == fixedY * signY)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == pointY * signY)
    #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == deltaX * signX)
    #expect(event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2) == fixedX * signX)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == pointX * signX)
}

@Test func TH04KeyboardExpiry() throws {
    let clock = OSAllocatedUnfairLock(initialState: TimeInterval(19))
    let expiredCount = OSAllocatedUnfairLock(initialState: 0)
    let session = InputInterceptHub.Session(
        options: .init(keyboardUntil: 20),
        failed: {},
        expired: { expiredCount.withLock { $0 += 1 } },
        uptime: { clock.withLock { $0 } })

    let keyDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    let keyUp = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false))
    let flags = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 56, keyDown: true))
    flags.type = .flagsChanged

    #expect(session.handle(.keyDown, keyDown) == nil)
    #expect(session.handle(.keyUp, keyUp) == nil)
    #expect(session.handle(.flagsChanged, flags) == nil)
    #expect(expiredCount.withLock { $0 } == 0)

    clock.withLock { $0 = 20 }
    let firstPass = try #require(session.handle(.keyDown, keyDown))
    #expect(firstPass.takeUnretainedValue() === keyDown)
    #expect(expiredCount.withLock { $0 } == 1)

    let secondPass = try #require(session.handle(.keyDown, keyDown))
    #expect(secondPass.takeUnretainedValue() === keyDown)
    #expect(expiredCount.withLock { $0 } == 1)
}

@Test func TH04TapDisabled() throws {
    for disabledType in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
        let failedCount = OSAllocatedUnfairLock(initialState: 0)
        let session = InputInterceptHub.Session(
            options: .init(keyboardUntil: 20, reverseVertical: true, reverseHorizontal: true),
            failed: { failedCount.withLock { $0 += 1 } },
            expired: {},
            uptime: { 19 })

        let keyDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        let disabledResult = try #require(session.handle(disabledType, keyDown))
        #expect(disabledResult.takeUnretainedValue() === keyDown)
        #expect(failedCount.withLock { $0 } == 1)

        let afterKey = try #require(session.handle(.keyDown, keyDown))
        #expect(afterKey.takeUnretainedValue() === keyDown)

        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 3, wheel2: -2, wheel3: 0))
        scroll.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        let deltaY = scroll.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let fixedY = scroll.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let pointY = scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let deltaX = scroll.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let fixedX = scroll.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let pointX = scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)

        let afterScroll = try #require(session.handle(.scrollWheel, scroll))
        #expect(afterScroll.takeUnretainedValue() === scroll)
        #expect(scroll.getIntegerValueField(.scrollWheelEventDeltaAxis1) == deltaY)
        #expect(scroll.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1) == fixedY)
        #expect(scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == pointY)
        #expect(scroll.getIntegerValueField(.scrollWheelEventDeltaAxis2) == deltaX)
        #expect(scroll.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2) == fixedX)
        #expect(scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == pointX)
    }
}

@Test func oneShotCollectsBothStreamsAndPreservesArgv() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = ManagedProcessEngine(runtimeDirectory: directory, ptyHelper: nil)
    let tool = CLIToolManifest(id: "one", title: "One", executable: "/bin/sh")
    engine.start(tool, arguments: ["-c", "printf '%s' \"$1\"; printf err >&2", "sample", "a b; x"], path: "/usr/bin:/bin")
    let result = try await waitFor(engine, id: tool.id) { !$0.state.active }
    #expect(result.state == .completed)
    #expect(result.stdout == "a b; x")
    #expect(result.log.contains("err"))
    #expect(result.exitCode == 0)
}

@Test func serviceHasSingleInstanceAndStopsProcessGroup() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = ManagedProcessEngine(runtimeDirectory: directory, ptyHelper: nil)
    var tool = CLIToolManifest(id: "service", title: "Service", executable: "/bin/sh")
    tool.lifecycle = .service
    tool.readyPattern = "ready"
    let marker = directory.appendingPathComponent("survived")
    let gate = directory.appendingPathComponent("release-child")
    // Keep the TERM-resistant child alive until the test explicitly releases it.
    // A fixed sleep can expire before the test task is scheduled on a busy runner.
    let script = """
    (trap '' TERM; printf rea; sleep .05; printf 'dy\\n';
    while [ ! -f "$2" ]; do [ -d "${2%/*}" ] || exit 1; sleep .05; done; touch "$1") & wait
    """
    engine.start(tool, arguments: ["-c", script, "test", marker.path, gate.path], path: "/usr/bin:/bin")
    defer {
        engine.stop(tool.id)
        try? Data().write(to: gate)
    }
    let active = try await waitFor(engine, id: tool.id) { $0.state == .ready || !$0.state.active }
    try #require(active.state == .ready)
    engine.start(tool, arguments: ["-c", "exit 42"], path: "/usr/bin:/bin")
    #expect(engine.snapshots()[tool.id]?.pid == active.pid)
    engine.stop(tool.id)
    let stopped = try await waitFor(engine, id: tool.id) { !$0.state.active }
    #expect(stopped.state == .stopped)
    try Data().write(to: gate)
    try await Task.sleep(for: .seconds(2))
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test func timeoutAndFastExitDoNotLeaveActiveRecords() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = ManagedProcessEngine(runtimeDirectory: directory, ptyHelper: nil)
    var tool = CLIToolManifest(id: "timeout", title: "Timeout", executable: "/bin/sleep")
    tool.timeout = 0.1
    engine.start(tool, arguments: ["10"], path: "/usr/bin:/bin")
    let result = try await waitFor(engine, id: tool.id) { !$0.state.active }
    #expect(result.state == .crashed)
    #expect(result.pid == nil)
    for i in 0..<8 {
        var fast = tool
        fast.id = "fast-\(i)"
        fast.executable = "/usr/bin/true"
        fast.timeout = 10
        engine.start(fast, arguments: [], path: "/usr/bin:/bin")
        let done = try await waitFor(engine, id: fast.id) { !$0.state.active }
        #expect(done.state == .completed)
    }
}

@Test func registryRejectsTraversalAndRetainsLastValidFileOnMalformedEdit() async throws {
    let path = tempDirectory()
    defer { try? FileManager.default.removeItem(at: path) }
    try await MainActor.run {
        let registry = ToolboxRegistry(root: path)
        let tool = CLIToolManifest(id: "valid", title: "Tool", executable: "/usr/bin/true")
        try registry.save(tool)
        #expect(registry.load() == [tool])
        try Data("invalid".utf8).write(to: registry.directory.appendingPathComponent("valid.json"))
        #expect(registry.load(previous: [tool]) == [tool])
    }
}

private func isPTYTestExecutable(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
}

@Test func ptyHasControllingTerminalAndAcceptsInput() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // make test supplies SwiftPM's actual product path (native or Swift Build).
    // For direct swift test, SwiftPM also exposes the debug product through .build/debug.
    let executable: URL
    if let path = ProcessInfo.processInfo.environment["DOCKHARBOR_TEST_EXECUTABLE"] {
        executable = URL(fileURLWithPath: path)
    } else {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var folder = Bundle.main.bundleURL
        var candidates = [URL]()
        for _ in 0..<6 {
            candidates.append(folder.appendingPathComponent("DockHarbor"))
            folder.deleteLastPathComponent()
        }
        candidates.append(repository.appendingPathComponent(".build/debug/DockHarbor"))
        executable = try #require(candidates.first(where: isPTYTestExecutable),
                                  "Could not find the built DockHarbor executable")
    }
    try #require(isPTYTestExecutable(executable), "Missing executable at \(executable.path)")
    let engine = ManagedProcessEngine(runtimeDirectory: directory, ptyHelper: executable)
    var tool = CLIToolManifest(id: "pty", title: "PTY", executable: "/bin/sh")
    tool.lifecycle = .pty
    tool.readyPattern = "terminal-ready"
    engine.start(tool, arguments: ["-c", "test -t 0 && test -t 1 && test -r /dev/tty || exit 4; echo terminal-ready; read line; echo received:\"$line\""], path: "/usr/bin:/bin")
    let ready = try await waitFor(engine, id: tool.id) { $0.state == .ready || !$0.state.active }
    #expect(ready.state == .ready)
    engine.send("hello terminal\n", to: tool.id)
    let result = try await waitFor(engine, id: tool.id) { !$0.state.active }
    #expect(result.state == .completed)
    #expect(result.log.contains("received:hello terminal"))
}

@Test func shutdownWaitsForRunningServicesAndDisablesRestart() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = ManagedProcessEngine(runtimeDirectory: directory, ptyHelper: nil)
    var tool = CLIToolManifest(id: "shutdown", title: "Shutdown", executable: "/bin/sleep")
    tool.lifecycle = .service
    tool.restartPolicy = .onFailure
    engine.start(tool, arguments: ["30"], path: "/usr/bin:/bin")
    let running = try await waitFor(engine, id: tool.id) { $0.state == .running }
    #expect(running.state == .running)
    await withCheckedContinuation { continuation in
        engine.shutdown { continuation.resume() }
    }
    #expect(engine.snapshots()[tool.id]?.state == .stopped)
    #expect(engine.snapshots()[tool.id]?.pid == nil)
}

@Test func manualRestartUsesEditedConfigurationAndDoesNotOverlap() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = ManagedProcessEngine(runtimeDirectory: directory, ptyHelper: nil)
    var tool = CLIToolManifest(id: "restart", title: "Old", executable: "/bin/sleep")
    tool.lifecycle = .service
    engine.start(tool, arguments: ["30"], path: "/usr/bin:/bin")
    let old = try await waitFor(engine, id: tool.id) { $0.state == .running }
    let oldPID = try #require(old.pid)
    tool.title = "New"
    tool.executable = "/bin/sh"
    engine.restart(tool, arguments: ["-c", "echo updated; sleep 30"], path: "/usr/bin:/bin")
    let current = try await waitFor(engine, id: tool.id) { $0.state == .running && $0.pid != oldPID && $0.log.contains("updated") }
    #expect(current.manifest.title == "New")
    #expect(current.log.contains("updated"))
    #expect(current.pid != oldPID)
    #expect(kill(oldPID, 0) == -1)
    engine.stop(tool.id)
    let stopped = try await waitFor(engine, id: tool.id) { !$0.state.active }
    #expect(stopped.state == .stopped)
}

@Test func TH22CrashBudget() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let recordedDelays = OSAllocatedUnfairLock(initialState: [TimeInterval]())
    let (changes, changeContinuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let engine = ManagedProcessEngine(
        runtimeDirectory: directory,
        ptyHelper: nil,
        onChange: { changeContinuation.yield(()) },
        restartDelay: { delay in
            recordedDelays.withLock { $0.append(delay) }
            return 0
        }
    )
    let marker = directory.appendingPathComponent("attempts")
    var tool = CLIToolManifest(id: "autocrash", title: "Crash", executable: "/bin/sh")
    tool.lifecycle = .service
    tool.restartPolicy = .onFailure
    engine.start(tool, arguments: ["-c", "echo attempt >> \"$1\"; exit 5", "test", marker.path], path: "/usr/bin:/bin")

    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + .seconds(5))
    timer.setEventHandler { changeContinuation.finish() }
    timer.resume()
    defer { timer.cancel() }

    var crashedSnapshot: ToolProcessSnapshot?
    if let current = engine.snapshots(logFor: tool.id)[tool.id], current.state == .crashed {
        crashedSnapshot = current
    } else {
        for await _ in changes {
            if let current = engine.snapshots(logFor: tool.id)[tool.id], current.state == .crashed {
                crashedSnapshot = current
                break
            }
        }
    }
    changeContinuation.finish()
    let (shutdownEvents, shutdownContinuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let shutdownTimer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    shutdownTimer.schedule(deadline: .now() + .seconds(5))
    shutdownTimer.setEventHandler {
        shutdownContinuation.yield(false)
        shutdownContinuation.finish()
    }
    shutdownTimer.resume()
    defer { shutdownTimer.cancel() }

    engine.shutdown {
        shutdownContinuation.yield(true)
        shutdownContinuation.finish()
    }
    var shutdownCompleted = false
    for await completed in shutdownEvents {
        shutdownCompleted = completed
        break
    }
    try #require(shutdownCompleted, "Timed out waiting for engine.shutdown to complete")

    let result = try #require(crashedSnapshot, "Timed out waiting for crashed state")
    #expect(result.state == .crashed)
    #expect(result.exitCode == 5)
    #expect(result.pid == nil)
    #expect(recordedDelays.withLock { $0 } == [2, 4])
    let attempts = try String(contentsOf: marker, encoding: .utf8)
    #expect(attempts.split(separator: "\n").count == 3)
}

@Test func logChunkingStripsTerminalControlSequencesAndBoundsPartialLines() {
    var log = BoundedLog(byteLimit: 40, lineLimit: 2)
    log.append(Data("old\nsecond\nthi".utf8))
    log.append(Data("rd".utf8))
    #expect(log.text == "second\nthird")
    #expect(sanitizedLog("\u{001B}[31mred\u{001B}[0m \u{001B}]0;title\u{0007}end") == "red end")
}

@Test func inputHubUsesOnlyRequestedEventMasks() {
    let none = InputInterceptHub.Options()
    #expect(none.mask == 0)
    let scroll = InputInterceptHub.Options(reverseVertical: true)
    #expect(scroll.mask == 1 << CGEventType.scrollWheel.rawValue)
    let locked = InputInterceptHub.Options(keyboardUntil: 20)
    let keyMask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) {
        $0 | (1 << $1.rawValue)
    }
    #expect(locked.mask == keyMask)
    let both = InputInterceptHub.Options(keyboardUntil: 20, reverseVertical: true)
    #expect(both.mask == keyMask | scroll.mask)
}

@MainActor
@Test func cliArgumentEditorIgnoresBlankLinesWithoutTrimmingArgumentValues() {
    #expect(AddCLIToolSheet.parseArguments("first\n\n  \n  with spaces  \nlast\n") == ["first", "  with spaces  ", "last"])
    #expect(AddCLIToolSheet.parseArguments("\n\t\n") == [])
}

@MainActor
@Test func trialFailureKeepsSeparateResultAndCanRunCorrectedDraft() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let controller = HarborToolboxController(root: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let invalid = CLIToolManifest(id: "draft", title: "Draft", executable: "/nonexistent/harbor-command")
    controller.runTrial(invalid)
    let deadline = ContinuousClock.now + .seconds(8)
    while controller.trialRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(controller.trialSnapshot?.state == .failed)
    #expect(controller.trialSnapshot?.message != nil)
    #expect(controller.displayTools.isEmpty)
    var corrected = invalid
    corrected.executable = "/bin/echo"
    corrected.args = ["corrected"]
    controller.runTrial(corrected)
    let next = ContinuousClock.now + .seconds(8)
    while controller.trialRunning && ContinuousClock.now < next { try await Task.sleep(for: .milliseconds(20)) }
    #expect(controller.trialSnapshot?.state == .completed)
    #expect(controller.trialSnapshot?.log.contains("corrected") == true)
    controller.endTrial()
    #expect(controller.trialSnapshot == nil)
    #expect(controller.displayTools.isEmpty)
    await withCheckedContinuation { continuation in controller.shutdown { continuation.resume() } }
}


@MainActor
@Test func pathCommitPersistsOnlyChangedValues() async throws {
    let directory = tempDirectory()
    let controller = HarborToolboxController(root: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("toolbox-settings.json")
    controller.commitPath("/custom/bin:/usr/bin")
    #expect(ToolboxRegistry(root: directory).loadSettings().path == "/custom/bin:/usr/bin")
    let oldDate = Date(timeIntervalSince1970: 1_000)
    try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: file.path)
    controller.commitPath("/custom/bin:/usr/bin")
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect(attributes[.modificationDate] as? Date == oldDate)
    await withCheckedContinuation { continuation in controller.shutdown { continuation.resume() } }
}

@Test func bentoSolverPacksDenseAcross6And4Columns() {
    // Prototype default mix: 2x2 + 2x1 + 2x1 + 2x1 + 1x1 + 1x1 fills 6x2 with zero gaps.
    let spans: [(Int, Int)] = [(2, 2), (2, 1), (2, 1), (2, 1), (1, 1), (1, 1)]
    let sixCol = ToolboxBentoSolver.solve(spans: spans, columns: 6)
    #expect(sixCol.totalRows == 2)
    #expect(sixCol.placements == [
        .init(column: 0, row: 0, colSpan: 2, rowSpan: 2),
        .init(column: 2, row: 0, colSpan: 2, rowSpan: 1),
        .init(column: 4, row: 0, colSpan: 2, rowSpan: 1),
        .init(column: 2, row: 1, colSpan: 2, rowSpan: 1),
        .init(column: 4, row: 1, colSpan: 1, rowSpan: 1),
        .init(column: 5, row: 1, colSpan: 1, rowSpan: 1),
    ])

    let fourCol = ToolboxBentoSolver.solve(spans: spans, columns: 4)
    #expect(fourCol.totalRows == 3)
    #expect(fourCol.placements[0] == .init(column: 0, row: 0, colSpan: 2, rowSpan: 2))
    #expect(fourCol.placements[1] == .init(column: 2, row: 0, colSpan: 2, rowSpan: 1))
    #expect(fourCol.placements[2] == .init(column: 2, row: 1, colSpan: 2, rowSpan: 1))
    #expect(fourCol.placements[3] == .init(column: 0, row: 2, colSpan: 2, rowSpan: 1))
    #expect(fourCol.placements[4] == .init(column: 2, row: 2, colSpan: 1, rowSpan: 1))
    #expect(fourCol.placements[5] == .init(column: 3, row: 2, colSpan: 1, rowSpan: 1))
}

@MainActor
@Test func tileSizePersistenceAndTransientEscapeStack() async throws {
    let directory = tempDirectory()
    let controller = HarborToolboxController(root: directory)
    defer { try? FileManager.default.removeItem(at: directory) }

    controller.setTileSize(.large, for: "keyboard")
    // Scroll only allows compact & wide, so large must be ignored.
    controller.setTileSize(.large, for: "scroll")
    controller.setTileSize(.compact, for: "scroll")

    let reloaded = ToolboxRegistry(root: directory).loadSettings()
    #expect(reloaded.nativeTileSizes["keyboard"] == .large)
    #expect(reloaded.nativeTileSizes["scroll"] == .compact)

    controller.isEditingWall = true
    controller.isShowingCatalog = true
    #expect(controller.isPresentingModal)
    #expect(controller.dismissTransientState())
    #expect(!controller.isShowingCatalog)
    #expect(controller.isEditingWall)
    #expect(controller.dismissTransientState())
    #expect(!controller.isEditingWall)
    #expect(!controller.dismissTransientState())

    controller.resetWallLayout()
    #expect(ToolboxRegistry(root: directory).loadSettings().nativeTileSizes.isEmpty)
    await withCheckedContinuation { continuation in controller.shutdown { continuation.resume() } }
}

@MainActor
@Test func tileDragCancellationAndDropPreserveModalAndOrderContracts() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let controller = HarborToolboxController(root: directory)
    controller.setPanelVisible(true)
    let original = controller.builtins.map(\.id)
    #expect(!controller.beginTileDrag("keyboard"))
    controller.isEditingWall = true
    #expect(!controller.dropTile("keyboard", onto: "scroll"))
    #expect(controller.beginTileDrag("keyboard"))
    #expect(controller.isPresentingModal)
    #expect(!controller.beginTileDrag("scroll"))
    // Leaving a target is not the end of the AppKit session. A canceled session clears the guard.
    controller.endTileDrag("keyboard")
    #expect(!controller.isPresentingModal)
    #expect(controller.builtins.map(\.id) == original)

    #expect(controller.beginTileDrag("keyboard"))
    #expect(controller.dropTile("keyboard", onto: "scroll"))
    #expect(controller.isDraggingTile)
    controller.endTileDrag("keyboard")
    #expect(!controller.isPresentingModal)
    #expect(controller.builtins.map(\.id) == Array(original.reversed()))
    #expect(controller.beginTileDrag("scroll"))
    #expect(controller.dismissTransientState())
    #expect(!controller.isDraggingTile)
    #expect(!controller.isPresentingModal)

    controller.isEditingWall = true
    #expect(controller.beginTileDrag("keyboard"))
    controller.isEditingWall = false
    #expect(!controller.isDraggingTile)
    controller.isEditingWall = true
    #expect(controller.beginTileDrag("keyboard"))
    controller.setPanelVisible(false)
    #expect(!controller.isDraggingTile)
    #expect(!controller.isEditingWall)
    await withCheckedContinuation { continuation in controller.shutdown { continuation.resume() } }
}

@MainActor
@Test func compactTilesKeepNativeOptionsWithoutCreatingRuntime() async throws {
    let directory = tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let controller = HarborToolboxController(root: directory)
    for tool in controller.builtins {
        controller.setTileSize(.compact, for: tool.id)
        #expect(controller.tileSize(for: tool) == .compact)
        #expect(controller.nativeOptions(for: tool) != nil)
    }
    #expect(controller.nativeCatalog.initializedIDs.isEmpty)
    await withCheckedContinuation { continuation in controller.shutdown { continuation.resume() } }
}
