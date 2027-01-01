import AppKit
import Testing
@testable import DockHarbor

// MARK: - Settings panes

/// Read from the live system: the whole point of enumerating rather than hard-coding is that the
/// list is right for whatever macOS this is, and only the real directory can show that.
@MainActor
@Test func settingsPanesAreFoundAndNamedTheWaySystemSettingsNamesThem() {
    let panes = SystemCatalog.settingsPanes()
    #expect(panes.count > 20, "found \(panes.count) panes — enumeration is probably broken")

    let names = Set(panes.map(\.name))
    // Names that come from the localised dictionary. Unlocalised these read
    // "AccessibilitySettingsExtension" and "WiFiSettings".
    for expected in ["Accessibility", "Displays", "Sound", "Keyboard"] {
        #expect(names.contains(expected), "missing \(expected); got \(names.sorted().prefix(8))")
    }
    // The one that has no localised name at all, and reads "PowerPreferences" without the
    // sidebar-name fallback.
    #expect(names.contains("Battery"))

    // No internal-looking leftovers.
    #expect(!names.contains { $0.hasSuffix("Extension") || $0.hasSuffix("SettingsExtension") })
}

/// Every pane has to be openable, and by the scheme we claim to use.
@MainActor
@Test func everyPaneOpensBySettingsURL() {
    for pane in SystemCatalog.settingsPanes() {
        guard case .open(let url) = pane.action else {
            Issue.record("\(pane.name) is not an open action")
            continue
        }
        #expect(url.scheme == "x-apple.systempreferences")
        #expect(!(url.absoluteString.dropFirst("x-apple.systempreferences:".count)).isEmpty)
        #expect(pane.category == .systemSettings)
        #expect(pane.url != nil)
    }
}

/// A pane Apple has retired outright declares every representation hidden.
@MainActor
@Test func panesRetiredOutrightAreLeftOut() {
    let names = Set(SystemCatalog.settingsPanes().map(\.name))
    // "Extensions" was folded into Login Items; its extension is present but fully hidden.
    #expect(!names.contains("DefaultExtensionEnablement"))
}

@MainActor
@Test func aMissingExtensionsDirectoryYieldsNothingRatherThanFailing() {
    let nowhere = URL(fileURLWithPath: "/var/empty/dockharbor-does-not-exist")
    #expect(SystemCatalog.settingsPanes(in: nowhere).isEmpty)
}

/// Only applied to the fallback name, and only to a genuine suffix.
@MainActor
@Test func internalSuffixesAreTrimmedWithoutEatingRealNames() {
    #expect(SystemCatalog.tidy("HeadphoneSettingsExtension") == "Headphone")
    #expect(SystemCatalog.tidy("CDs & DVDs Settings Extension") == "CDs & DVDs")
    #expect(SystemCatalog.tidy("Displays") == "Displays")
    // A name that *is* the suffix keeps itself rather than becoming empty.
    #expect(SystemCatalog.tidy("Settings") == "Settings")
    #expect(SystemCatalog.tidy("Extension") == "Extension")
}

// MARK: - Folders

private func makeTH17FolderFixture() throws -> (root: URL, home: URL, downloads: URL, apps: URL, utilities: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let home = root.appendingPathComponent("Home")
    let downloads = home.appendingPathComponent("Downloads")
    let pictures = home.appendingPathComponent("Pictures")
    let apps = root.appendingPathComponent("Applications")
    let utilities = root.appendingPathComponent("MissingUtilities")
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
    try Data("not-a-directory".utf8).write(to: pictures)
    return (root, home, downloads, apps, utilities)
}

@MainActor
@Test func TH17FoldersAreOnesThatExist() throws {
    let fixture = try makeTH17FolderFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let folders = SystemCatalog.folders(
        home: fixture.home, applications: fixture.apps, utilities: fixture.utilities)
    #expect(folders.map { $0.url?.path } == [fixture.home.path, fixture.downloads.path, fixture.apps.path])
    for folder in folders {
        let url = try #require(folder.url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(folder.category == .folders)
        #expect(folder.symbolName == "folder")
    }
}

// MARK: - Power

@MainActor
@Test func everyPowerActionIsOfferedAndCarriesNoFile() {
    let power = SystemCatalog.power()
    #expect(power.count == PowerAction.allCases.count)
    for entry in power {
        guard case .power = entry.action else {
            Issue.record("\(entry.name) is not a power action")
            continue
        }
        // No file behind it, which is why the row needs a symbol.
        #expect(entry.url == nil)
        #expect(entry.symbolName != nil)
        #expect(entry.category == .power)
    }
}

/// Sleep is one keystroke from being undone; the other three end the session and can lose work.
/// A launcher you drive by typing is exactly where a mistyped Return lands one row off.
@MainActor
@Test func onlyTheDisruptivePowerActionsAskFirst() {
    #expect(PowerAction.sleep.needsConfirmation == false)
    #expect(PowerAction.logOut.needsConfirmation)
    #expect(PowerAction.restart.needsConfirmation)
    #expect(PowerAction.shutDown.needsConfirmation)
    // The ones that ask say so in their title.
    for action in PowerAction.allCases {
        #expect(action.title.hasSuffix("…") == action.needsConfirmation)
        #expect(!action.searchName.hasSuffix("…"))
    }
}

/// Four distinct Apple events. A copy-paste slip here would offer Restart and shut the Mac down.
@MainActor
@Test func eachPowerActionSendsItsOwnEvent() {
    let ids = PowerAction.allCases.map(\.eventID)
    #expect(Set(ids).count == PowerAction.allCases.count)
    #expect(PowerAction.sleep.eventID == AEEventID(kAESleep))
    #expect(PowerAction.logOut.eventID == AEEventID(kAELogOut))
    #expect(PowerAction.restart.eventID == AEEventID(kAERestart))
    #expect(PowerAction.shutDown.eventID == AEEventID(kAEShutDown))
}

// MARK: - Placement in the list

/// The launcher has always opened on applications. System rows are appended, so they must sort
/// after every application category — including "Other", which is still applications.
@MainActor
@Test func systemSectionsSortAfterEveryApplicationSection() {
    let categories: [AppCategory] = [
        .power, .folders, .systemSettings, .other,
        AppCategory(title: "Utilities"), AppCategory(title: "Developer Tools"),
    ]
    let sorted = categories.sorted()
    // Applications A–Z, then Other (still applications), then the system sections in their own
    // deliberate order — Power last.
    #expect(sorted.map(\.title) == [
        "Developer Tools", "Utilities", "Other", "System Settings", "Folders", "Power",
    ])
}

/// One search has to reach all of it — that is the reason for appending rather than adding a mode.
@MainActor
@Test func TH17OneSearchReachesApplicationsPanesFoldersAndPower() throws {
    let fixture = try makeTH17FolderFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let safariURL = URL(fileURLWithPath: "/Applications/Safari.app")
    let displaysURL = try #require(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension"))
    let displays = CatalogEntry(
        action: .open(displaysURL),
        name: "Displays",
        category: .systemSettings,
        symbolName: "gearshape")
    let fixtureFolders = SystemCatalog.folders(
        home: fixture.home, applications: fixture.apps, utilities: fixture.utilities)
    let downloadsEntry = try #require(fixtureFolders.first { $0.url?.path == fixture.downloads.path })
    let downloadsURL = try #require(downloadsEntry.url)
    let entries = [
        CatalogEntry(url: safariURL, name: "Safari"),
        displays,
    ] + fixtureFolders + SystemCatalog.power()

    func firstAction(_ query: String) -> CatalogEntry.Action? {
        LauncherContent.matches(in: entries, query: query).first?.action
    }
    #expect(firstAction("safa") == .launch(safariURL))
    #expect(firstAction("displ") == .open(displaysURL))
    #expect(firstAction(downloadsEntry.name) == .open(downloadsURL))
    #expect(firstAction(PowerAction.restart.searchName) == .power(.restart))
}

/// The button row is laid out straight from `allCases`, so that order *is* the on-screen order.
/// Least destructive first, so Shut Down is at the far end from Sleep rather than beside it.
@MainActor
@Test func thePowerButtonsRunLeastToMostDestructive() {
    #expect(PowerAction.allCases.first == .sleep)
    #expect(PowerAction.allCases.last == .shutDown)
    #expect(PowerAction.allCases == [.sleep, .logOut, .restart, .shutDown])
    // Every button needs a symbol to draw and a tooltip to name itself; icon-only controls that
    // cannot say what they are would be four indistinguishable glyphs.
    for action in PowerAction.allCases {
        #expect(!action.symbolName.isEmpty)
        #expect(!action.title.isEmpty)
    }
}

/// The folders keep the Finder's sidebar order rather than becoming an alphabetical list starting
/// with Applications.
@MainActor
@Test func TH17TheFolderSectionKeepsTheFinderOrder() throws {
    let fixture = try makeTH17FolderFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let expected = SystemCatalog.folders(
        home: fixture.home, applications: fixture.apps, utilities: fixture.utilities)
    let sections = LauncherContent.sections(
        source: .allApps, entries: expected, query: "")
    let folders = try #require(sections.first { $0.title == "Folders" })
    #expect(folders.entries.map { $0.url?.path } == [fixture.home.path, fixture.downloads.path, fixture.apps.path])
    #expect(folders.entries.map(\.name) == expected.map(\.name))
}

/// Applications are still sorted by name — the exception is only for the system sections.
@MainActor
@Test func applicationSectionsAreStillAlphabetical() {
    let category = AppCategory(title: "Productivity")
    let entries = ["Zed", "Alpha", "Mid"].map {
        CatalogEntry(url: URL(fileURLWithPath: "/Applications/\($0).app"), name: $0, category: category)
    }
    let sections = LauncherContent.sections(source: .allApps, entries: entries, query: "")
    #expect(sections.first?.entries.map(\.name) == ["Alpha", "Mid", "Zed"])
}

@MainActor
@Test func TH24PaneDirectory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("th24-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func writeAppex(
        folder: String,
        bundleID: String,
        displayName: String,
        extensionPoint: String = "com.apple.Settings.extension.ui",
        allowsScheme: Bool = true,
        representations: [[String: Any]]
    ) throws {
        let contents = root.appendingPathComponent("\(folder).appex/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundlePackageType": "XPC!",
            "CFBundleDisplayName": displayName,
            "EXAppExtensionAttributes": [
                "EXExtensionPointIdentifier": extensionPoint,
                "SettingsExtensionAttributes": [
                    "allowsXAppleSystemPreferencesURLScheme": allowsScheme,
                    "representations": representations,
                ],
            ],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    let validID = "com.example.settings.mixed"
    try writeAppex(
        folder: "Mixed",
        bundleID: validID,
        displayName: "Mixed Pane",
        representations: [["hidden": false], ["hidden": true]])
    try writeAppex(
        folder: "AllHidden",
        bundleID: "com.example.settings.hidden",
        displayName: "Hidden Pane",
        representations: [["hidden": true], ["hidden": true]])
    try writeAppex(
        folder: "WrongPoint",
        bundleID: "com.example.settings.wrongpoint",
        displayName: "Wrong Point",
        extensionPoint: "com.apple.Other.extension.ui",
        representations: [["hidden": false]])
    try writeAppex(
        folder: "NoScheme",
        bundleID: "com.example.settings.noscheme",
        displayName: "No Scheme",
        allowsScheme: false,
        representations: [["hidden": false]])

    let panes = SystemCatalog.settingsPanes(in: root)
    #expect(panes.count == 1)
    let pane = try #require(panes.first)
    let expectedURL = try #require(URL(string: "x-apple.systempreferences:\(validID)"))
    #expect(pane.action == .open(expectedURL))
    #expect(pane.url == expectedURL)
    #expect(pane.category == .systemSettings)
    #expect(pane.name == "Mixed Pane")

    let missingPlist = root.appendingPathComponent("MissingPlist.appex/Contents")
    try FileManager.default.createDirectory(at: missingPlist, withIntermediateDirectories: true)
    let afterMissing = SystemCatalog.settingsPanes(in: root)
    #expect(afterMissing == panes)
}
