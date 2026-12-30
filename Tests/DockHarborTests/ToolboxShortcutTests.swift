import Carbon.HIToolbox
import Testing
import HarborToolboxKit
@testable import DockHarbor

@Test func toolboxShortcutsRejectDuplicatesReservedKeysAndTypingKeys() {
    let good = KeyCombination(keyCode: kVK_ANSI_K, modifiers: [.control, .option])
    let reserved = KeyCombination.revealDefault
    let system = KeyCombination(keyCode: kVK_Space, modifiers: [.command, .option])
    let duplicate = KeyCombination(keyCode: kVK_ANSI_J, modifiers: [.control, .option])
    let typing = KeyCombination(keyCode: kVK_ANSI_A, modifiers: [])
    let plan = ToolboxHotKeyPlan(bindings: [
        "good": ToolboxShortcut(good),
        "reserved": ToolboxShortcut(reserved),
        "system": ToolboxShortcut(system),
        "duplicate1": ToolboxShortcut(duplicate),
        "duplicate2": ToolboxShortcut(duplicate),
        "typing": ToolboxShortcut(typing),
        "bad-mask": ToolboxShortcut(keyCode: good.keyCode, modifiers: good.modifiers.rawValue | 1),
    ], reserved: [reserved], system: [system])
    #expect(plan.registered == ["good": good])
    #expect(plan.rejected == ["reserved", "system", "duplicate1", "duplicate2", "typing", "bad-mask"])
}

@Test func coreShortcutRecorderRefusesExistingToolboxBinding() {
    let candidate = KeyCombination(keyCode: kVK_ANSI_K, modifiers: [.control, .option])
    let review = HotKeyReview(settings: Settings(), system: [], toolbox: [candidate])
    #expect(review.refusal(of: candidate, for: .reveal) == .toolbox(candidate))
}
