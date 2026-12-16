import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import FileFoundry

private let letters: [UInt16: String] = [UInt16(kVK_ANSI_C): "c", UInt16(kVK_ANSI_K): "k"]
private func name(_ code: UInt16) -> String? { letters[code] }
private let ctrlOptC = KeyShortcut(keyCode: UInt16(kVK_ANSI_C), modifiers: [.control, .option])
private let cmdK = KeyShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: .command)

@MainActor private final class FakeRegistrar: HotKeyRegistrar {
    var onPress: (@MainActor (UInt32) -> Void)?
    var live: [UInt32: (UInt32, UInt32)] = [:]
    var refuse: Set<UInt32> = []   // key codes macOS refuses
    var calls = 0
    func register(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> OSStatus {
        calls += 1
        if refuse.contains(keyCode) { return OSStatus(eventHotKeyExistsErr) }
        live[id] = (keyCode, modifiers)
        return noErr
    }
    func unregister(id: UInt32) { live[id] = nil }
}

@Test func shortcutDisplayUsesSymbolsInMacOrder() {
    #expect(ctrlOptC.displayString(keyName: name) == "⌃⌥C")
    #expect(KeyShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .shift, .control, .option]).displayString(keyName: name) == "⌃⌥⇧⌘K")
    #expect(KeyShortcut(keyCode: UInt16(kVK_Space), modifiers: .command).displayString(keyName: name) == "⌘Space")
    #expect(KeyShortcut(keyCode: UInt16(kVK_LeftArrow), modifiers: .option).displayString(keyName: name) == "⌥←")
    #expect(KeyShortcut(keyCode: UInt16(kVK_F5), modifiers: .control).displayString(keyName: name) == "⌃F5")
    #expect(KeyShortcut(keyCode: 200, modifiers: .command).displayString(keyName: name) == "⌘Key 200")
}

@Test func shortcutNeedsControlOptionOrCommand() {
    #expect(ctrlOptC.isValid && cmdK.isValid)
    #expect(!KeyShortcut(keyCode: 8, modifiers: .shift).isValid)
    #expect(!KeyShortcut(keyCode: 8, modifiers: []).isValid)
    #expect(KeyShortcut(keyCode: 8, modifiers: [.shift, .option]).isValid)
    #expect(KeyShortcut(keyCode: 8, modifiers: [.capsLock, .function, .command]).modifiers == .command)
}

@Test func shortcutRoundTripsThroughJSON() throws {
    let data = try JSONEncoder().encode(ctrlOptC)
    #expect(try JSONDecoder().decode(KeyShortcut.self, from: data) == ctrlOptC)
}

@Test func shortcutConvertsToCarbonAndMenuValues() {
    #expect(ctrlOptC.carbonModifiers == UInt32(controlKey | optionKey))
    #expect(cmdK.carbonModifiers == UInt32(cmdKey))
    #expect(cmdK.menuKeyEquivalent(keyName: name) == "k")
    #expect(cmdK.menuModifierMask == .command)
    #expect(KeyShortcut(keyCode: UInt16(kVK_F1), modifiers: .command).menuKeyEquivalent(keyName: name) == String(UnicodeScalar(UInt32(NSF1FunctionKey))!))
    #expect(KeyShortcut(keyCode: UInt16(kVK_Space), modifiers: .command).menuKeyEquivalent(keyName: name) == " ")
    #expect(KeyShortcut(keyCode: 200, modifiers: .command).menuKeyEquivalent(keyName: name) == "")
}

@MainActor @Test func creatingTheCenterRegistersNothing() {
    let registrar = FakeRegistrar()
    _ = GlobalShortcutCenter(registrar: registrar)
    #expect(registrar.calls == 0 && registrar.live.isEmpty)
}

@MainActor @Test func centerRegistersFiresReplacesAndClears() {
    let registrar = FakeRegistrar()
    let center = GlobalShortcutCenter(registrar: registrar)
    var fired = 0
    #expect(center.set(ctrlOptC, for: "camera") { fired += 1 } == .registered)
    let id = registrar.live.keys.first!
    registrar.onPress?(id)
    #expect(fired == 1)
    #expect(center.set(cmdK, for: "camera") { fired += 10 } == .registered)
    #expect(registrar.live.count == 1 && registrar.live[id]?.0 == UInt32(kVK_ANSI_K))
    registrar.onPress?(id)
    #expect(fired == 11)
    center.clear("camera")
    #expect(registrar.live.isEmpty && center.shortcut(for: "camera") == nil)
}

@MainActor @Test func centerRejectsInvalidDuplicateAndRefusedShortcuts() {
    let registrar = FakeRegistrar()
    let center = GlobalShortcutCenter(registrar: registrar)
    #expect(center.set(KeyShortcut(keyCode: 8, modifiers: .shift), for: "a") {} == .invalid)
    #expect(center.set(ctrlOptC, for: "a") {} == .registered)
    #expect(center.set(ctrlOptC, for: "b") {} == .duplicate(of: "a"))
    registrar.refuse = [UInt32(kVK_ANSI_K)]
    #expect(center.set(cmdK, for: "a") {} == .ownedByAnotherApp)
    #expect(center.shortcut(for: "a") == ctrlOptC) // the old one stays
    #expect(registrar.live.count == 1 && registrar.live.values.first?.0 == UInt32(kVK_ANSI_C))
    #expect(ShortcutAssignment.ownedByAnotherApp.message() != nil && ShortcutAssignment.registered.message() == nil)
}

@MainActor @Test func suspendReleasesHotKeysAndResumeBringsThemBack() {
    enum Action: String { case camera }
    let registrar = FakeRegistrar()
    let center = GlobalShortcutCenter(registrar: registrar)
    var fired = 0
    center.set(ctrlOptC, for: Action.camera) { fired += 1 }
    let id = registrar.live.keys.first!
    center.suspend()
    #expect(registrar.live.isEmpty && center.shortcut(for: "camera") == ctrlOptC)
    registrar.onPress?(id)
    #expect(fired == 0)
    registrar.refuse = [UInt32(kVK_ANSI_C)]
    #expect(center.resume() == ["camera": .ownedByAnotherApp])
    registrar.refuse = []
    center.suspend()
    #expect(center.resume().isEmpty && registrar.live.count == 1)
}
