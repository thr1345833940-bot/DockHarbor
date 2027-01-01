import Foundation
import Testing
@testable import DockHarbor

@Suite struct AppUninstallerTests {
    private func makeSandbox() throws -> (root: URL, home: URL, appURL: URL, cleanup: () -> Void) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dockharbor-uninstall-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let apps = root.appendingPathComponent("Applications", isDirectory: true)
        let appURL = apps.appendingPathComponent("MyCoolApp.app", isDirectory: true)
        let fm = FileManager.default

        try fm.createDirectory(at: appURL.appendingPathComponent("Contents/PlugIns/MyWidget.appex/Contents"), withIntermediateDirectories: true)
        try writePlist(["CFBundleIdentifier": "com.example.mycoolapp", "CFBundleShortVersionString": "2.1.0"],
                       to: appURL.appendingPathComponent("Contents/Info.plist"))
        try writePlist(["CFBundleIdentifier": "com.example.mycoolapp.widget"],
                       to: appURL.appendingPathComponent("Contents/PlugIns/MyWidget.appex/Contents/Info.plist"))
        try Data(repeating: 0xAA, count: 4096).write(to: appURL.appendingPathComponent("Contents/payload.bin"))

        for dir in [
            "Library/Application Support",
            "Library/Caches",
            "Library/Containers",
            "Library/Group Containers",
            "Library/Preferences/ByHost",
            "Library/Saved Application State",
            "Library/WebKit",
            "Library/HTTPStorages",
            "Library/Logs/DiagnosticReports",
            "Library/Cookies",
            "Library/LaunchAgents",
            "Library/Application Scripts",
        ] {
            try fm.createDirectory(at: home.appendingPathComponent(dir), withIntermediateDirectories: true)
        }

        return (root, home, appURL, { try? fm.removeItem(at: root) })
    }

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url)
    }

    @Test func inspectExtractsBundleIDVersionAndEmbeddedPluginIDs() throws {
        let (_, _, appURL, cleanup) = try makeSandbox()
        defer { cleanup() }

        let target = AppUninstallerService.inspect(appURL: appURL)
        #expect(target.appName == "MyCoolApp")
        #expect(target.bundleID == "com.example.mycoolapp")
        #expect(target.version == "2.1.0")
        #expect(target.subBundleIDs == ["com.example.mycoolapp.widget"])
        #expect(target.allBundleIDs.contains("com.example.mycoolapp"))
        #expect(target.allBundleIDs.contains("com.example.mycoolapp.widget"))
    }

    @Test func scanFindsAssociatedLeftoversAndProtectsSharedAndUnrelatedItems() throws {
        let (_, home, appURL, cleanup) = try makeSandbox()
        defer { cleanup() }
        let fm = FileManager.default
        let lib = home.appendingPathComponent("Library")

        // Expected matches
        let appSupport = lib.appendingPathComponent("Application Support/MyCoolApp")
        let cache = lib.appendingPathComponent("Caches/com.example.mycoolapp")
        let pref = lib.appendingPathComponent("Preferences/com.example.mycoolapp.plist")
        let byHost = lib.appendingPathComponent("Preferences/ByHost/com.example.mycoolapp.12345.plist")
        let widgetContainer = lib.appendingPathComponent("Containers/com.example.mycoolapp.widget")
        let savedState = lib.appendingPathComponent("Saved Application State/com.example.mycoolapp.savedState")
        let launchAgent = lib.appendingPathComponent("LaunchAgents/com.example.mycoolapp.helper.plist")
        let crash = lib.appendingPathComponent("Logs/DiagnosticReports/MyCoolApp_2026-12-29.ips")
        let groupContainer = lib.appendingPathComponent("Group Containers/ABCDE12345.com.example.mycoolapp")

        // Unrelated / protected traps that MUST NOT match
        let unrelated = lib.appendingPathComponent("Application Support/MyCoolAppExtra")
        let applePref = lib.appendingPathComponent("Preferences/com.apple.mycoolapp.plist")
        let otherCrash = lib.appendingPathComponent("Logs/DiagnosticReports/OtherApp_2026-12-29.ips")

        for dir in [appSupport, cache, widgetContainer, savedState, groupContainer, unrelated] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 0x01, count: 1024).write(to: dir.appendingPathComponent("data.bin"))
        }
        for file in [pref, byHost, launchAgent, crash, applePref, otherCrash] {
            try Data(repeating: 0x02, count: 128).write(to: file)
        }

        let target = AppUninstallerService.inspect(appURL: appURL)
        let found = AppUninstallerService.scan(target: target, homeDirectory: home, includeApplication: true)
        let names = Set(found.map(\.displayName))

        #expect(names.contains("MyCoolApp.app"))
        #expect(names.contains("MyCoolApp"))
        #expect(names.contains("com.example.mycoolapp"))
        #expect(names.contains("com.example.mycoolapp.plist"))
        #expect(names.contains("com.example.mycoolapp.12345.plist"))
        #expect(names.contains("com.example.mycoolapp.widget"))
        #expect(names.contains("com.example.mycoolapp.savedState"))
        #expect(names.contains("com.example.mycoolapp.helper.plist"))
        #expect(names.contains("MyCoolApp_2026-12-29.ips"))
        #expect(names.contains("ABCDE12345.com.example.mycoolapp"))

        // Safety checks
        #expect(!names.contains("MyCoolAppExtra"))
        #expect(!names.contains("com.apple.mycoolapp.plist"))
        #expect(!names.contains("OtherApp_2026-12-29.ips"))

        // Shared group container MUST default to unchecked.
        let groupItem = try #require(found.first { $0.kind == .groupContainers })
        #expect(!groupItem.isSelected)

        // Regular leftovers and app bundle default to checked and report non-zero size.
        let appItem = try #require(found.first { $0.kind == .application })
        #expect(appItem.isSelected)
        #expect(appItem.sizeBytes > 0)
    }

    @Test func siblingProductAndSharedCopyAreProtectedAndHeuristicsRequireReview() throws {
        let (_, home, appURL, cleanup) = try makeSandbox()
        defer { cleanup() }
        let lib = home.appendingPathComponent("Library")
        let paths = [
            "Application Support/MyCoolApp",
            "Caches/com.example.mycoolapp",
            "Caches/com.example.mycoolapp-ide",
            "Caches/com.example.mycoolapp.extra",
            "Preferences/ByHost/com.example.mycoolapp.12345678-1234-1234-1234-123456789012.plist",
        ]
        for path in paths {
            try FileManager.default.createDirectory(at: lib.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let target = AppUninstallerService.inspect(appURL: appURL)
        var sibling = CatalogEntry(url: home.appendingPathComponent("MyCoolApp IDE.app"), name: "MyCoolApp IDE")
        sibling.bundleID = "com.example.mycoolapp-ide"
        let items = AppUninstallerService.scan(target: target, homeDirectory: home, otherApplications: [sibling])
        #expect(!items.contains { $0.displayName == "com.example.mycoolapp-ide" })
        #expect(items.first { $0.displayName == "MyCoolApp" }?.isSelected == false)
        #expect(items.first { $0.displayName == "MyCoolApp" }?.requiresReview == true)
        #expect(items.first { $0.displayName == "com.example.mycoolapp.extra" }?.isSelected == false)
        #expect(items.first { $0.displayName == "com.example.mycoolapp" }?.isSelected == true)
        #expect(items.first { $0.displayName.contains("12345678") }?.isSelected == true)
        sibling.bundleID = target.bundleID
        let shared = AppUninstallerService.scan(target: target, homeDirectory: home, otherApplications: [sibling])
        #expect(shared.map(\.kind) == [.application])
    }

    @Test func genericNamesDoNotTriggerLooseLeftoverMatching() {
        #expect(!AppUninstallerService.isSafeNameForMatching("Mail"))
        #expect(!AppUninstallerService.isSafeNameForMatching("App"))
        #expect(!AppUninstallerService.isSafeNameForMatching("Notes"))
        #expect(!AppUninstallerService.isSafeNameForMatching("Go"))
        #expect(AppUninstallerService.isSafeNameForMatching("Spotify"))
        #expect(AppUninstallerService.isSafeNameForMatching("微信"))
    }

    @Test func appFailureOrCancellationLeavesLeftoversUntouched() async {
        let appURL = URL(fileURLWithPath: "/Applications/Protected.app")
        let leftoverURL = URL(fileURLWithPath: "/Users/test/Library/Application Support/Protected")
        let items = [
            UninstallItem(url: appURL, kind: .application, sizeBytes: 100, isSelected: true),
            UninstallItem(url: leftoverURL, kind: .applicationSupport, sizeBytes: 50, isSelected: true),
        ]

        // Failure on the app bundle must stop before touching leftovers.
        let failResult = await AppUninstallerService.moveSelectedToTrash(items: items, appURL: appURL) { urls in
            #expect(urls == [appURL])
            return ([], [(appURL, "Permission denied")], false)
        }
        #expect(!failResult.removedApplication)
        #expect(!failResult.wasCancelled)
        #expect(failResult.removedURLs.isEmpty)
        #expect(failResult.failures.count == 1)

        // User cancelling Finder auth must stop cleanly without error or touching leftovers.
        let cancelResult = await AppUninstallerService.moveSelectedToTrash(items: items, appURL: appURL) { urls in
            #expect(urls == [appURL])
            return ([], [], true)
        }
        #expect(!cancelResult.removedApplication)
        #expect(cancelResult.wasCancelled)
        #expect(cancelResult.removedURLs.isEmpty)
        #expect(cancelResult.failures.isEmpty)
    }

    private actor BatchRecorder {
        var batches: [[URL]] = []
        func record(_ urls: [URL]) { batches.append(urls) }
    }

    @Test func TH01RemovalBatches() async {
        let app = URL(fileURLWithPath: "/Applications/Sample.app")
        let cacheX = URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.sample.x")
        let cacheY = URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.sample.y")
        let unselectedZ = URL(fileURLWithPath: "/Users/test/Library/Group Containers/com.example.sample.z")
        let items = [
            UninstallItem(url: app, kind: .application, sizeBytes: 100, isSelected: true),
            UninstallItem(url: cacheX, kind: .caches, sizeBytes: 20, isSelected: true),
            UninstallItem(url: cacheY, kind: .caches, sizeBytes: 30, isSelected: true),
            UninstallItem(url: unselectedZ, kind: .groupContainers, sizeBytes: 40, isSelected: false),
        ]
        let recorder = BatchRecorder()
        let result = await AppUninstallerService.moveSelectedToTrash(items: items, appURL: app) { urls in
            await recorder.record(urls)
            return (urls, [], false)
        }
        let batches = await recorder.batches
        #expect(batches == [[app], [cacheX, cacheY]])
        #expect(result.removedURLs == [app, cacheX, cacheY])
        #expect(result.removedApplication)
        #expect(!result.wasCancelled)
        #expect(result.failures.isEmpty)
    }

    @Test func TH01PartialRemoval() async throws {
        let app = URL(fileURLWithPath: "/Applications/Sample.app")
        let cacheX = URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.sample.x")
        let cacheY = URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.sample.y")
        let unselectedZ = URL(fileURLWithPath: "/Users/test/Library/Group Containers/com.example.sample.z")
        let items = [
            UninstallItem(url: app, kind: .application, sizeBytes: 100, isSelected: true),
            UninstallItem(url: cacheX, kind: .caches, sizeBytes: 20, isSelected: true),
            UninstallItem(url: cacheY, kind: .caches, sizeBytes: 30, isSelected: true),
            UninstallItem(url: unselectedZ, kind: .groupContainers, sizeBytes: 40, isSelected: false),
        ]

        let partial = await AppUninstallerService.moveSelectedToTrash(items: items, appURL: app) { urls in
            if urls == [app] { return ([app], [], false) }
            return ([cacheX], [(cacheY, "denied")], false)
        }
        #expect(partial.removedApplication)
        #expect(!partial.wasCancelled)
        #expect(partial.removedURLs == [app, cacheX])
        try #require(partial.failures.count == 1)
        #expect(partial.failures[0].url == cacheY)
        #expect(partial.failures[0].reason == "denied")

        let cancelledSecond = await AppUninstallerService.moveSelectedToTrash(items: items, appURL: app) { urls in
            if urls == [app] { return ([app], [], false) }
            return ([cacheX], [], true)
        }
        #expect(cancelledSecond.wasCancelled)
        #expect(cancelledSecond.removedApplication)
        #expect(cancelledSecond.removedURLs == [app, cacheX])
        #expect(cancelledSecond.failures.isEmpty)

        let noneSelected = items.map { item in
            var copy = item
            copy.isSelected = false
            return copy
        }
        let recorder = BatchRecorder()
        let empty = await AppUninstallerService.moveSelectedToTrash(items: noneSelected, appURL: app) { urls in
            await recorder.record(urls)
            return (urls, [], false)
        }
        #expect(await recorder.batches.isEmpty)
        #expect(!empty.removedApplication)
        #expect(!empty.wasCancelled)
        #expect(empty.removedURLs.isEmpty)
        #expect(empty.failures.isEmpty)
    }
}
