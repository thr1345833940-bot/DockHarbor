import Foundation
import Testing
@testable import DockHarbor

@Test func aStaleRequestCannotFinishANewerRequest() {
    var requests = RequestTokens()
    let old = requests.begin("app")
    requests.invalidate("app")
    let new = requests.begin("app")
    let staleFinished = requests.finish("app", token: old)
    #expect(!staleFinished)
    #expect(requests.contains("app"))
    let currentFinished = requests.finish("app", token: new)
    #expect(currentFinished)
    #expect(!requests.contains("app"))
}

@Test func invalidatingAllRequestsRejectsTheirCompletions() {
    var requests = RequestTokens()
    let token = requests.begin("app")
    requests.invalidateAll()
    let finished = requests.finish("app", token: token)
    #expect(!finished)
}

@MainActor
@Test func mediumAppsReplaceOnlyBrokenLinks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let persistence = Persistence(directory: root)
    let folder = persistence.ensureMediumAppsFolder()
    let app = root.appendingPathComponent("Example.app", isDirectory: true)
    try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"),
        withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": "test.example"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: app.appendingPathComponent("Contents/Info.plist"))
    let link = folder.appendingPathComponent("Example · test.example.app")
    try FileManager.default.createSymbolicLink(atPath: link.path,
        withDestinationPath: root.appendingPathComponent("Missing.app").path)
    try persistence.addToMediumApps(app)
    #expect(persistence.containsInMediumApps(app))
    persistence.removeFromMediumApps(app)
    try Data("keep".utf8).write(to: link)
    #expect(throws: (any Error).self) { try persistence.addToMediumApps(app) }
    #expect(try Data(contentsOf: link) == Data("keep".utf8))
}

@MainActor
@Test func mediumAppsRecognizeRelativeLinks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let persistence = Persistence(directory: root)
    let folder = persistence.ensureMediumAppsFolder()
    let app = root.appendingPathComponent("Example.app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("Example.app").path,
        withDestinationPath: "../Example.app")
    #expect(persistence.containsInMediumApps(app))
    persistence.removeFromMediumApps(app)
    #expect(!persistence.containsInMediumApps(app))
}

@Test func supersededActivationCannotConsumeLatestWindowRequest() {
    var requests = RequestTokens()
    let first = requests.begin("window")
    let second = requests.begin("window")
    let oldFinished = requests.finish("window", token: first)
    #expect(!oldFinished)
    let latestFinished = requests.finish("window", token: second)
    #expect(latestFinished)
    let third = requests.begin("window")
    requests.invalidateAll()
    let cancelledFinished = requests.finish("window", token: third)
    #expect(!cancelledFinished)
}
