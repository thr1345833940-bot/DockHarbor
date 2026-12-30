import Foundation
import os
import Testing
@testable import DockHarbor

private func fixture() -> (roots: [URL], cleanup: () -> Void) {
    let base = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("dockharbor-catalog-\(UUID().uuidString)")
    let apps = base.appendingPathComponent("Apps")
    let system = base.appendingPathComponent("SysApps")
    let utilities = system.appendingPathComponent("Utilities")
    let buried = utilities.appendingPathComponent("Deep")

    let manager = FileManager.default
    for bundle in ["Zebra.app", "Alpha.app"] {
        try? manager.createDirectory(at: apps.appendingPathComponent(bundle), withIntermediateDirectories: true)
    }
    for bundle in ["Mango.app", "Alpha.app"] {
        try? manager.createDirectory(at: system.appendingPathComponent(bundle), withIntermediateDirectories: true)
    }
    try? manager.createDirectory(at: utilities.appendingPathComponent("Terminal.app"), withIntermediateDirectories: true)
    try? manager.createDirectory(at: buried.appendingPathComponent("Buried.app"), withIntermediateDirectories: true)

    return ([apps, system], { try? manager.removeItem(at: base) })
}

@Test func catalogIsSortedByName() {
    let (roots, cleanup) = fixture()
    defer { cleanup() }
    let names = AppCatalog.scan(roots: roots, extras: []).map(\.name)
    #expect(names == ["Alpha", "Alpha", "Mango", "Terminal", "Zebra"])
}

/// Utilities lives one level down and must be picked up; anything deeper is a developer's folder
/// tree, not an app directory, and walking it would be slow for nothing.
@Test func catalogReachesUtilitiesButNoDeeper() {
    let (roots, cleanup) = fixture()
    defer { cleanup() }
    let names = AppCatalog.scan(roots: roots, extras: []).map(\.name)
    #expect(names.contains("Terminal"))
    #expect(!names.contains("Buried"))
}

/// Separate installations may have the same display name. Retain both for precise management.
@Test func duplicateBundleNamesAreKeptAsSeparatePaths() {
    let (roots, cleanup) = fixture()
    defer { cleanup() }
    let entries = AppCatalog.scan(roots: roots, extras: [])
    let alphas = entries.filter { $0.name == "Alpha" }
    #expect(alphas.count == 2)
    #expect(Set(alphas.compactMap { $0.url?.path }).count == 2)
}

@Test func missingRootsAreSkipped() {
    let entries = AppCatalog.scan(roots: [URL(fileURLWithPath: "/nope-\(UUID().uuidString)")], extras: [])
    #expect(entries.isEmpty)
}

@Test func theRealCatalogFindsInstalledApps() {
    let entries = AppCatalog.scan()
    #expect(entries.count > 20)
    #expect(entries.contains { $0.name == "Finder" })
    // Sorted, deduplicated, and never containing a bundle from inside another bundle.
    #expect(!entries.contains { $0.url?.path.contains(".app/Contents") == true })
}

/// Truly background-only daemons (`LSBackgroundOnly`) are excluded from the launcher, while
/// menu-bar / accessory UI apps (`LSUIElement`, such as Splits, Telas, Zones, Snipaste) are real
/// user-launchable applications and remain listed.
@Test func backgroundOnlyDaemonsAreExcludedWhileMenuBarUIAppsAreKept() {
    let (roots, cleanup) = fixture()
    defer { cleanup() }
    write(plist: ["LSUIElement": true], into: roots[0].appendingPathComponent("Zebra.app"))
    write(plist: ["LSBackgroundOnly": "1"], into: roots[0].appendingPathComponent("Alpha.app"))

    let names = AppCatalog.scan(roots: roots, extras: []).map(\.name)
    #expect(names.contains("Zebra"))
    // A separate Alpha installation without the background-only flag still belongs in the catalog.
    let alpha = AppCatalog.scan(roots: roots, extras: []).filter { $0.name == "Alpha" }
    #expect(alpha.count == 1)
    #expect(alpha.first?.url?.path.contains("/SysApps/") == true)
    #expect(names.contains("Mango"))
}

/// A bundle with no readable Info.plist is an ordinary app, never a reason to drop it.
@Test func aBundleWithoutAnInfoPlistIsStillListed() {
    let (roots, cleanup) = fixture()
    defer { cleanup() }
    #expect(AppCatalog.scan(roots: roots, extras: []).contains { $0.name == "Mango" })
}

@Test func theDeclaredCategoryWins() {
    let (roots, cleanup) = fixture()
    defer { cleanup() }
    write(plist: ["LSApplicationCategoryType": "public.app-category.developer-tools"],
          into: roots[0].appendingPathComponent("Zebra.app"))

    let zebra = AppCatalog.scan(roots: roots, extras: []).first { $0.name == "Zebra" }
    #expect(zebra?.category.title == "Developer Tools")
}

/// The Utilities folders are a category in everything but the metadata, and almost nothing in them
/// declares one.
@Test func theUtilitiesFolderStandsInForAMissingCategory() {
    let (roots, cleanup) = fixture()
    defer { cleanup() }
    let entries = AppCatalog.scan(roots: roots, extras: [])
    #expect(entries.first { $0.name == "Terminal" }?.category == .utilities)
    #expect(entries.first { $0.name == "Mango" }?.category == .other)
}

private func write(plist: [String: Any], into bundle: URL) {
    let contents = bundle.appendingPathComponent("Contents")
    try? FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let data = try? PropertyListSerialization.data(
        fromPropertyList: plist, format: .xml, options: 0)
    try? data?.write(to: contents.appendingPathComponent("Info.plist"))
}


@MainActor
@Test func explicitUninstallCannotRepublishAnInFlightCatalogSnapshot() async {
    let url = URL(fileURLWithPath: "/Applications/FixtureRemoved.app")
    let entry = CatalogEntry(url: url, name: "FixtureRemoved")
    let gate = DispatchSemaphore(value: 0)
    let count = OSAllocatedUnfairLock(initialState: 0)
    let service = AppCatalogService { _ in
        let first = count.withLock { value in
            value += 1
            return value == 1
        }
        if first {
            _ = gate.wait(timeout: .now() + 3)
            return [entry]
        }
        return []
    }
    var publishedRemoved = false
    service.onChange = { if service.entries.contains(entry) { publishedRemoved = true } }
    defer { service.onChange = nil; gate.signal() }
    service.refreshIfStale()
    for _ in 0..<100 where count.withLock({ $0 }) == 0 {
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(count.withLock { $0 } == 1)
    service.forget(url: url)
    gate.signal()
    for _ in 0..<100 where count.withLock({ $0 }) < 2 {
        try? await Task.sleep(for: .milliseconds(10))
    }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(count.withLock { $0 } >= 2)
    #expect(!publishedRemoved)
    #expect(service.entries.isEmpty)
}
