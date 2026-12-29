import Foundation
import Testing
@testable import DockHarbor

@Suite struct DisplaySettingsTests {
    @Test func effectiveSettingsMergeOverridesOntoGlobalSettings() {
        var settings = Settings()
        settings.edge = .bottom
        settings.spanMode = .fullSpan
        settings.barSize = .small
        settings.itemStyle = .expanded
        settings.autohide = false

        let key = "splits:Splits 3"
        settings.setDisplayOverride(
            DisplayOverride(
                displayName: "Splits 3",
                edge: .right,
                itemStyle: .compact,
                autohide: true),
            for: key)

        let effective = settings.effectiveSettings(for: key)
        #expect(effective.edge == .right)
        #expect(effective.itemStyle == .compact)
        #expect(effective.autohide == true)
        // Unspecified fields keep global defaults.
        #expect(effective.spanMode == .fullSpan)
        #expect(effective.barSize == .small)
        // Other displays stay untouched.
        #expect(settings.effectiveSettings(for: "splits:Splits 2") == settings)
    }

    @Test func showBarOverrideTakesPrecedenceOverScreenMode() {
        var settings = Settings()
        settings.screenMode = .menuBarScreen
        let physicalKey = "UUID-AW3423DWF"
        let splitsKey = "splits:Splits 2"

        #expect(settings.showsBar(on: physicalKey, isMenuBarScreen: true))
        #expect(!settings.showsBar(on: splitsKey, isMenuBarScreen: false))

        settings.setDisplayOverride(DisplayOverride(showBar: false), for: physicalKey)
        settings.setDisplayOverride(DisplayOverride(showBar: true), for: splitsKey)

        #expect(!settings.showsBar(on: physicalKey, isMenuBarScreen: true))
        #expect(settings.showsBar(on: splitsKey, isMenuBarScreen: false))
    }

    @Test func perDisplayWindowFilteringEnablesDisplayTracking() {
        var settings = Settings()
        settings.screenMode = .allScreens
        #expect(!settings.needsPerDisplayWindows)
        #expect(!settings.filtersWindows(on: "splits:Splits 1"))

        settings.setDisplayOverride(DisplayOverride(onlyOwnWindows: true), for: "splits:Splits 1")
        #expect(settings.needsPerDisplayWindows)
        #expect(settings.filtersWindows(on: "splits:Splits 1"))
        #expect(!settings.filtersWindows(on: "splits:Splits 2"))
    }

    @Test func emptyOverridesArePrunedAndValidOverridesRoundTrip() throws {
        var settings = Settings()
        settings.setDisplayOverride(DisplayOverride(displayName: "Splits 1"), for: "splits:Splits 1")
        #expect(settings.displayOverrides.isEmpty)

        settings.setDisplayOverride(
            DisplayOverride(displayName: "Splits 1", showBar: true, edge: .left, onlyOwnWindows: true),
            for: "splits:Splits 1")
        settings.keepWindowsClearOfBar = false

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(Settings.self, from: encoded)
        #expect(decoded == settings)

        settings.setDisplayOverride(nil, for: "splits:Splits 1")
        #expect(settings.displayOverrides.isEmpty)
    }
}
