import Foundation
import Testing
@testable import HarborToolboxKit

@MainActor
private final class SampleNativeTool: ToolboxTool {
    var activity: ToolboxActivity = .idle
    let context: ToolboxToolContext
    init(context: ToolboxToolContext) { self.context = context }
    func invoke(restoring: Bool) {
        activity = activity.isActive ? .idle : .active
        context.changed()
    }
    func shutdown() { activity = .idle; context.changed() }
}

@MainActor
private final class NativeFixture {
    var creations: [String: Int] = [:]
    var options: [String: [String: String]] = [:]
    let catalog: ToolboxNativeCatalog

    init(count: Int, restore: String? = nil) {
        // Retain counts independently while constructing the factory table.
        let tally = Tally()
        let definitions = (0..<count).map { index in
            let id = "tool-\(index)"
            return ToolboxToolDefinition(id: id, title: "Tool \(index)", symbol: "gear",
                category: ToolboxCategory.allCases[index % ToolboxCategory.allCases.count],
                interaction: [.toggle, .action, .menu][index % 3],
                defaultPinned: index < 2, keywords: ["alias-\(index)"],
                shouldRestore: { $0.bool("restore") },
                make: { context in
                    tally.counts[id, default: 0] += 1
                    return SampleNativeTool(context: context)
                })
        }
        catalog = ToolboxNativeCatalog(definitions: definitions)
        if let restore { options[restore] = ["restore": "true"] }
        catalog.context = { [weak self] id in
            guard let self else { return nil }
            return ToolboxToolContext(read: { [weak self] key in self?.options[id]?[key] },
                write: { [weak self] key, value in self?.options[id, default: [:]][key] = value },
                activity: { [weak self] in self?.catalog.activity(for: id) ?? .idle },
                changed: { [weak self] in self?.catalog.didChange(id) },
                updateOptions: { [weak self] in self?.catalog.updateOptions(id) },
                invoke: { [weak self] in self?.catalog.invoke(id) },
                claimInput: { _ in true }, releaseInput: {}, isInputAuthorized: { true },
                requestInputAuthorization: {}, report: { _ in })
        }
        catalog.onChange = { [weak self] in self?.creations = tally.counts }
    }

    private final class Tally { var counts: [String: Int] = [:] }
}

@MainActor
@Test func nativeCatalogueOfThirtyToolsStaysLazyAndSearchFindsHiddenTools() throws {
    let fixture = NativeFixture(count: 30)
    let catalog = fixture.catalog
    let pinned: Set<String> = ["tool-0", "tool-1"]
    #expect(catalog.visible(pinned: pinned, order: [], query: "", runningOnly: false).map(\.id) == ["tool-0", "tool-1"])
    #expect(catalog.visible(pinned: pinned, order: [], query: " alias-29 ", runningOnly: false).map(\.id) == ["tool-29"])
    #expect(catalog.visible(pinned: [], order: [], query: ToolboxCategory.productivity.title, runningOnly: false).count > 0)
    #expect(catalog.initializedIDs.isEmpty)
    #expect(fixture.creations.isEmpty)

    catalog.invoke("tool-29")
    #expect(catalog.initializedIDs == ["tool-29"])
    #expect(fixture.creations["tool-29"] == 1)
    #expect(catalog.visible(pinned: pinned, order: [], query: "", runningOnly: true).map(\.id) == ["tool-29"])
    catalog.invoke("tool-29")
    #expect(catalog.initializedIDs.isEmpty)
    #expect(catalog.activeIDs.isEmpty)
    catalog.invoke("tool-29")
    #expect(fixture.creations["tool-29"] == 2)
    catalog.shutdown()
    #expect(catalog.initializedIDs.isEmpty)
}

@MainActor
@Test func onlyExplicitlyRestoredToolInitializesOnLaunch() {
    let fixture = NativeFixture(count: 30, restore: "tool-18")
    fixture.catalog.restoreConfiguredTools()
    #expect(fixture.creations == ["tool-18": 1])
    #expect(fixture.catalog.activeIDs == ["tool-18"])
    fixture.catalog.shutdown()
    #expect(fixture.catalog.initializedIDs.isEmpty)
}

@Test func legacyToolboxSettingsMigratePinnedOrderAndOptionsWithoutChangingExplicitChoices() throws {
    let legacy = Data(#"{"showKeyboard":false,"showScroll":true,"reverseScroll":true,"reverseHorizontal":true,"lockMinutes":15,"nativeOrder":["scroll","keyboard"]}"#.utf8)
    let decoded = try JSONDecoder().decode(ToolboxSettings.self, from: legacy)
    #expect(decoded.nativePinnedIDs == ["scroll"])
    #expect(decoded.nativeOrder == ["scroll", "keyboard"])
    #expect(decoded.nativeOptions["scroll"] == ["enabled": "true", "horizontal": "true"])
    #expect(decoded.nativeOptions["keyboard"] == ["minutes": "15"])
    let roundTrip = try JSONDecoder().decode(ToolboxSettings.self, from: JSONEncoder().encode(decoded))
    #expect(roundTrip == decoded)
    #expect(try JSONDecoder().decode(ToolboxSettings.self, from: Data(#"{"nativePinnedIDs":[]}"#.utf8)).nativePinnedIDs == [])
    #expect(try JSONDecoder().decode(ToolboxSettings.self, from: Data(#"{}"#.utf8)).nativePinnedIDs == nil)
}

@MainActor
@Test func panelOrderPersistsAcrossHiddenToolsAndSearchDoesNotCreateRuntime() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let controller = HarborToolboxController(root: root)
    #expect(controller.pinnedIDs == ["keyboard", "scroll"])
    controller.setPinned("keyboard", false)
    #expect(controller.visibleBuiltins.map(\.id) == ["scroll"])
    controller.query = "keyboard"
    #expect(controller.visibleBuiltins.map(\.id) == ["keyboard"])
    #expect(controller.nativeCatalog.initializedIDs.isEmpty)
    controller.query = ""
    controller.setPinned("keyboard", true)
    controller.moveBuiltin("scroll", to: "keyboard")
    #expect(controller.visibleBuiltins.map(\.id) == ["scroll", "keyboard"])
    controller.setNativeShortcut(.init(keyCode: 0, modifiers: 6144), for: "keyboard")
    controller.setPinned("keyboard", false)
    #expect(controller.nativeShortcuts["keyboard"] != nil)
    #expect(controller.nativeCatalog.initializedIDs.isEmpty)
    let persisted = ToolboxRegistry(root: root).loadSettings()
    #expect(persisted.nativePinnedIDs == ["scroll"])
    #expect(persisted.nativeOrder == ["scroll", "keyboard"])
    #expect(persisted.nativeShortcuts["keyboard"] == .init(keyCode: 0, modifiers: 6144))
    await withCheckedContinuation { continuation in
        controller.shutdown { continuation.resume() }
    }
}

@MainActor
@Test func inputClaimsShareOneConfigurationAndRestoreOnRejectedNewClaim() {
    var applied: [InputInterceptHub.Options] = []
    var shouldRejectCombined = false
    let coordinator = ToolboxInputCoordinator { configuration in
        applied.append(configuration)
        return !(shouldRejectCombined && configuration.keyboardUntil != nil && configuration.reverseVertical)
    }
    let scroll = InputInterceptHub.Options(reverseVertical: true, reverseHorizontal: true)
    let keyboard = InputInterceptHub.Options(keyboardUntil: 50)
    #expect(applied.isEmpty)
    #expect(coordinator.claim("scroll", scroll))
    #expect(coordinator.claim("scroll", scroll))
    #expect(applied == [scroll])
    shouldRejectCombined = true
    #expect(!coordinator.claim("keyboard", keyboard))
    #expect(applied.last == scroll)
    shouldRejectCombined = false
    #expect(coordinator.claim("keyboard", keyboard))
    #expect(applied.last?.keyboardUntil == 50)
    #expect(!coordinator.claim("other-keyboard", .init(keyboardUntil: 80)))
    #expect(applied.last?.keyboardUntil == 50)
    var expired: Set<String> = []
    coordinator.onLost = { ids, wasExpired in if wasExpired { expired = ids } }
    coordinator.lockExpired()
    #expect(applied.last == scroll)
    #expect(expired == ["keyboard"])
    coordinator.release("scroll")
    #expect(applied.last?.mask == 0)
}

@MainActor
@Test func inputClaimRollbackFailureReleasesExistingOwners() {
    var lost: Set<String> = []
    var applies: [InputInterceptHub.Options] = []
    var fail = false
    let service = ToolboxInputCoordinator { options in
        applies.append(options)
        return !fail || options.mask == 0
    }
    service.onLost = { ids, expired in
        #expect(!expired)
        lost = ids
    }
    #expect(service.claim("scroll", .init(reverseVertical: true)))
    fail = true
    #expect(!service.claim("keyboard", .init(keyboardUntil: 50)))
    #expect(lost == ["scroll"])
    #expect(applies.last?.mask == 0)
}

@MainActor
@Test func deniedNativeInputDoesNotCreateAnActiveLockOrClearSavedRestorePreference() {
    var values: [String: String] = ["enabled": "true"]
    var claims = 0
    var failures: [String] = []
    let context = ToolboxToolContext(
        read: { values[$0] },
        write: { values[$0] = $1 },
        activity: { .idle },
        changed: {}, updateOptions: {}, invoke: {},
        claimInput: { _ in claims += 1; return true },
        releaseInput: {}, isInputAuthorized: { false },
        requestInputAuthorization: {}, report: { failures.append($0) })
    let keyboard = KeyboardLockTool(context: context)
    keyboard.invoke(restoring: false)
    #expect(keyboard.activity == .idle)
    let scroll = ScrollReverserTool(context: context)
    scroll.invoke(restoring: true)
    #expect(scroll.activity == .idle)
    #expect(values["enabled"] == "true")
    #expect(claims == 0)
    #expect(failures.count == 2)
}

@MainActor
@Test func inputShutdownClearsAllClaimsAndRejectsLateReconfiguration() {
    var applied: [InputInterceptHub.Options] = []
    let coordinator = ToolboxInputCoordinator { options in
        applied.append(options)
        return true
    }
    #expect(coordinator.claim("keyboard", .init(keyboardUntil: 50)))
    #expect(coordinator.claim("scroll", .init(reverseVertical: true)))
    coordinator.shutdown()
    #expect(applied.last?.mask == 0)
    #expect(!coordinator.claim("late", .init(keyboardUntil: 80)))
    coordinator.release("keyboard")
    coordinator.lockExpired()
    #expect(applied.last?.mask == 0)
}
