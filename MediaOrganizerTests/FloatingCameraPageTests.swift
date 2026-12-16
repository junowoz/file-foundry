import AppKit
import Carbon.HIToolbox
import Foundation
import SwiftUI
import Testing
@testable import FileFoundry

// MARK: - Helpers

@MainActor private final class PageRegistrar: HotKeyRegistrar {
    var onPress: (@MainActor (UInt32) -> Void)?
    var live: [UInt32: UInt32] = [:]   // hot key id to key code
    var refuse: Set<UInt32> = []
    func register(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> OSStatus {
        if refuse.contains(keyCode) { return OSStatus(eventHotKeyExistsErr) }
        live[id] = keyCode
        return noErr
    }
    func unregister(id: UInt32) { live[id] = nil }
}

private func scratchDefaults() -> UserDefaults {
    let name = "ff-page-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private let ctrlOpt: NSEvent.ModifierFlags = [.control, .option]

// MARK: - Menu

@MainActor
private func fullMenu(shortcuts: [FloatingCameraShortcutAction: KeyShortcut] = [:], shape: FloatingCameraShape = .squircle) -> NSMenu {
    let menu = NSMenu()
    FloatingCameraMenu.populate(menu, state: FloatingCameraMenuState(
        state: .on, shape: shape, height: 240, cameraID: nil, devices: [], mirrored: false,
        centerStageSupported: false, centerStageEnabled: false, aspect: .sixteenNine, corner: .topLeft,
        textOn: true, ringLightOn: true, shortcuts: shortcuts), target: nil, action: nil)
    return menu
}

@Test @MainActor func menuHasTextRingLightShapeRatiosAndPositions() {
    let m = fullMenu()
    #expect(m.item(withTitle: "Text")?.state == .on)
    #expect(m.item(withTitle: "Ring Light")?.state == .on)
    #expect(m.item(withTitle: "Shape")?.submenu?.items.map(\.title) == ["Circle", "Squircle", "Square", "Rectangle", "", "1:1", "3:2", "4:3", "16:9"])
    #expect(m.item(withTitle: "Shape")?.submenu?.item(withTitle: "16:9")?.state == .on)
    #expect(m.item(withTitle: "Position")?.submenu?.items.map(\.title) == ["Top Left", "Top Right", "Bottom Left", "Bottom Right"])
    #expect(m.item(withTitle: "Position")?.submenu?.item(withTitle: "Top Left")?.state == .on)
    #expect(m.item(withTitle: "Mirror Image")?.state == .off)
}

@Test @MainActor func menuRatiosAreOffForTheCircle() {
    let ratios = fullMenu(shape: .circle).item(withTitle: "Shape")?.submenu?.items.filter { $0.title.contains(":") }
    #expect(ratios?.count == 4 && ratios?.allSatisfy { !$0.isEnabled && $0.state == .off } == true)
}

@Test @MainActor func menuShowsTheConfiguredShortcuts() {
    let toggle = FloatingCameraShortcutAction.toggleCamera.defaultShortcut
    let larger = KeyShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .shift])
    let m = fullMenu(shortcuts: [.toggleCamera: toggle, .larger: larger])
    let hide = m.item(withTitle: "Hide Camera")
    #expect(hide?.keyEquivalent == toggle.menuKeyEquivalent && hide?.keyEquivalentModifierMask == ctrlOpt)
    let item = m.item(withTitle: "Size")?.submenu?.item(withTitle: "Larger")
    #expect(item?.keyEquivalent == larger.menuKeyEquivalent && item?.keyEquivalentModifierMask == [.command, .shift])
    // No shortcut, no key equivalent; and only actions that have a menu item show one.
    #expect(m.item(withTitle: "Mirror Image")?.keyEquivalent == "")
    #expect(m.item(withTitle: "Size")?.submenu?.item(withTitle: "Smaller")?.keyEquivalent == "")
    #expect(m.item(withTitle: "Quit File Foundry")?.keyEquivalent == "")
}

// MARK: - Shortcut persistence

@Test func shortcutDefaultsUseKeyCodesForTheBrackets() {
    let defaults = FloatingCameraShortcutStore(defaults: scratchDefaults()).load()
    #expect(FloatingCameraShortcutAction.allCases.count == 6)
    for action in FloatingCameraShortcutAction.allCases {
        #expect(defaults[action] == .some(action.defaultShortcut))
        #expect(action.defaultShortcut.modifiers == ctrlOpt)
    }
    #expect(FloatingCameraShortcutAction.larger.defaultShortcut.keyCode == 30)
    #expect(FloatingCameraShortcutAction.smaller.defaultShortcut.keyCode == 33)
}

@Test func shortcutStoreKeepsChangedAndClearedShortcuts() {
    let store = FloatingCameraShortcutStore(defaults: scratchDefaults())
    var shortcuts = store.load()
    let custom = KeyShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: .command)
    shortcuts[.toggleCamera] = .some(custom)
    shortcuts[.mirror] = .some(nil)
    store.save(shortcuts)
    let loaded = store.load()
    #expect(loaded[.toggleCamera] == .some(custom))
    #expect(loaded[.mirror] == .some(nil))   // cleared stays cleared
    #expect(loaded[.larger] == .some(FloatingCameraShortcutAction.larger.defaultShortcut))
}

@Test func shortcutStoreWritesNothingWhileEverythingIsDefault() {
    let defaults = scratchDefaults()
    let store = FloatingCameraShortcutStore(defaults: defaults)
    var shortcuts = store.load()
    shortcuts[.mirror] = .some(nil)
    store.save(shortcuts)
    #expect(defaults.data(forKey: FloatingCameraShortcutStore.key) != nil)
    store.save(FloatingCameraShortcutStore(defaults: scratchDefaults()).load())   // all defaults again
    #expect(defaults.data(forKey: FloatingCameraShortcutStore.key) == nil)
}

@Test func shortcutStoreFallsBackToDefaultsForCorruptData() {
    let defaults = scratchDefaults()
    let store = FloatingCameraShortcutStore(defaults: defaults)
    let expected = store.load()
    for junk in [Data("not json".utf8), Data("[1,2]".utf8), Data("{}".utf8)] {
        defaults.set(junk, forKey: FloatingCameraShortcutStore.key)
        #expect(store.load() == expected)
    }
    defaults.set("a string", forKey: FloatingCameraShortcutStore.key)
    #expect(store.load() == expected)
}

@Test func shortcutStoreDropsOnlyTheDamagedEntries() throws {
    let defaults = scratchDefaults()
    let store = FloatingCameraShortcutStore(defaults: defaults)
    let good = KeyShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: .command)
    var entry = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(["shortcut": good])) as? [String: Any])
    entry["extra"] = 1
    let json: [String: Any] = [
        "toggleCamera": entry,
        "toggleText": ["shortcut": "bad"],                                   // wrong type: default
        "toggleRingLight": ["shortcut": ["keyCode": 8, "rawModifiers": 0]], // no modifier: not a valid global shortcut, default
        "mirror": [String: Any](),                                           // no shortcut: cleared
        "unknownAction": ["shortcut": NSNull()]
    ]
    defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: FloatingCameraShortcutStore.key)
    let loaded = store.load()
    #expect(loaded[.toggleCamera] == .some(good))
    #expect(loaded[.toggleText] == .some(FloatingCameraShortcutAction.toggleText.defaultShortcut))
    #expect(loaded[.toggleRingLight] == .some(FloatingCameraShortcutAction.toggleRingLight.defaultShortcut))
    #expect(loaded[.mirror] == .some(nil))
    #expect(loaded.count == 6)
}

// MARK: - Shortcut model

@Test @MainActor func shortcutsRegisterOnlyWhenAsked() {
    let registrar = PageRegistrar()
    let model = FloatingCameraShortcuts(store: FloatingCameraShortcutStore(defaults: scratchDefaults()),
                                        center: GlobalShortcutCenter(registrar: registrar), perform: { _ in })
    #expect(registrar.live.isEmpty)
    model.registerAll()
    #expect(registrar.live.count == 6)
    model.registerAll()
    #expect(registrar.live.count == 6)
    #expect(model.problems.isEmpty && model.isDefault)
}

@Test @MainActor func aRefusedDefaultIsAnInlineProblemNotACrash() {
    let registrar = PageRegistrar()
    registrar.refuse = [UInt32(kVK_ANSI_C)]
    let model = FloatingCameraShortcuts(store: FloatingCameraShortcutStore(defaults: scratchDefaults()),
                                        center: GlobalShortcutCenter(registrar: registrar), perform: { _ in })
    model.registerAll()
    #expect(registrar.live.count == 5)
    #expect(model.problems[.toggleCamera] == "Another app or macOS already uses this shortcut.")
    #expect(model.problems.count == 1)
    // Choosing another one clears the note.
    let result = model.assign(KeyShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: ctrlOpt), to: .toggleCamera)
    #expect(result == .registered && model.problems.isEmpty)
}

@Test @MainActor func assigningClearsPersistsAndRefusesDuplicates() {
    let defaults = scratchDefaults()
    let store = FloatingCameraShortcutStore(defaults: defaults)
    let model = FloatingCameraShortcuts(store: store, center: GlobalShortcutCenter(registrar: PageRegistrar()), perform: { _ in })
    model.registerAll()
    #expect(model.assign(nil, to: .mirror) == .cleared)
    #expect(model.shortcut(for: .mirror) == nil && model.assigned[.mirror] == nil)
    #expect(store.load()[.mirror] == .some(nil))
    let taken = FloatingCameraShortcutAction.larger.defaultShortcut
    #expect(model.assign(taken, to: .smaller) == .duplicate(of: "larger"))
    #expect(model.shortcut(for: .smaller) == FloatingCameraShortcutAction.smaller.defaultShortcut)
    #expect(model.assign(KeyShortcut(keyCode: 8, modifiers: .shift), to: .smaller) == .invalid)
    model.restoreDefaults()
    #expect(model.isDefault && defaults.data(forKey: FloatingCameraShortcutStore.key) == nil)
    #expect(model.shortcut(for: .mirror) == FloatingCameraShortcutAction.mirror.defaultShortcut)
}

@Test @MainActor func aPressedHotKeyRunsItsActionOnce() {
    let registrar = PageRegistrar()
    var ran: [FloatingCameraShortcutAction] = []
    let model = FloatingCameraShortcuts(store: FloatingCameraShortcutStore(defaults: scratchDefaults()),
                                        center: GlobalShortcutCenter(registrar: registrar), perform: { ran.append($0) })
    model.registerAll()
    let id = registrar.live.first { $0.value == UInt32(kVK_ANSI_T) }!.key
    registrar.onPress?(id)
    #expect(ran == [.toggleText])
}

// MARK: - Colors

@Test func colorsConvertToSRGB() {
    let c = FloatingCameraColor(Color(.sRGB, red: 0.2, green: 0.4, blue: 0.6, opacity: 0.5))
    #expect(abs(c.red - 0.2) < 0.01 && abs(c.green - 0.4) < 0.01 && abs(c.blue - 0.6) < 0.01 && abs(c.alpha - 0.5) < 0.01)
    let back = FloatingCameraColor(c.color)
    #expect(abs(back.red - c.red) < 0.01 && abs(back.alpha - c.alpha) < 0.01)
}

@Test func colorsOutsideSRGBStayInsideRange() {
    let p3 = FloatingCameraColor(Color(.displayP3, red: 1, green: 0, blue: 0))
    for part in [p3.red, p3.green, p3.blue, p3.alpha] { #expect((0...1).contains(part)) }
    #expect(p3.red > 0.99 && p3.green < 0.01)
    #expect(FloatingCameraColor(.white) == .white)
}

// MARK: - Position, fonts, formats

@Test func positionPickerListsFourCornersAndAnUnselectableCustom() {
    let all = FloatingCameraPositionChoice.all
    #expect(all.map(\.title) == ["Top Left", "Top Right", "Bottom Left", "Bottom Right", "Custom"])
    #expect(all.map(\.isSelectable) == [true, true, true, true, false])
    #expect(FloatingCameraPositionChoice(corner: nil) == all.last)
    #expect(FloatingCameraPositionChoice(corner: .bottomLeft).corner == .bottomLeft)
    #expect(Set(all.map(\.id)).count == 5)
}

@Test func fontOptionsKeepTheSavedFamily() {
    #expect(FloatingCameraFonts.options(installed: ["A", "B"], selected: nil) == ["A", "B"])
    #expect(FloatingCameraFonts.options(installed: ["A", "B"], selected: "B") == ["A", "B"])
    #expect(FloatingCameraFonts.options(installed: ["A"], selected: "Gone") == ["Gone", "A"])
    #expect(FloatingCameraFonts.options(installed: [], selected: "Gone") == ["Gone"])
}

@Test @MainActor func sliderValuesAreFormatted() {
    #expect(FloatingCameraFormat.signed(0, neutral: 0, span: 0.5) == "0")
    #expect(FloatingCameraFormat.signed(0.25, neutral: 0, span: 0.5) == "+50")
    #expect(FloatingCameraFormat.signed(0.5, neutral: 1, span: 0.5) == "-100")
    #expect(FloatingCameraFormat.percent(0.08) == "8%")
    #expect(FloatingCameraFormat.zoom(1.25) == "1.2x" || FloatingCameraFormat.zoom(1.25) == "1.3x")
    #expect(FloatingCameraFormat.points(239.6) == "240 pt")
    #expect(FloatingCameraLightTab.temperatureName(0.1) == "Warm" && FloatingCameraLightTab.temperatureName(0.5) == "Neutral" && FloatingCameraLightTab.temperatureName(0.9) == "Cool")
}

// MARK: - Menu bar launch

@Test func menuBarLaunchFlagIsRecognized() {
    #expect(LoginItemAgent.isMenuBarLaunch(["/Applications/File Foundry.app/Contents/MacOS/FileFoundry", "--menu-bar"]))
    #expect(LoginItemAgent.isMenuBarLaunch(["FileFoundry", "-psn_0_1", "--menu-bar"]))
    #expect(!LoginItemAgent.isMenuBarLaunch(["FileFoundry"]))
    #expect(!LoginItemAgent.isMenuBarLaunch([]))
    #expect(!LoginItemAgent.isMenuBarLaunch(["--menu-bar"]))   // the first argument is the program
    #expect(!LoginItemAgent.isMenuBarLaunch(["FileFoundry", "--menu-bars", "menu-bar"]))
    #expect(!LoginItemAgent.isMenuBarLaunch(["FileFoundry", "--close-forgotten-servers"]))
}
