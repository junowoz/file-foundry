import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - KeyShortcut

/// A key code plus modifiers. Only control, option, shift and command are kept.
struct KeyShortcut: Codable, Hashable, Sendable {
    var keyCode: UInt16
    private var rawModifiers: UInt

    static let relevantModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: rawModifiers) }

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        rawModifiers = modifiers.intersection(Self.relevantModifiers).rawValue
    }

    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        self.init(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    /// A global shortcut needs control, option or command; shift alone would hijack normal typing.
    var isValid: Bool { !modifiers.isDisjoint(with: [.control, .option, .command]) }

    var carbonModifiers: UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.control) { result |= UInt32(controlKey) }
        if modifiers.contains(.option) { result |= UInt32(optionKey) }
        if modifiers.contains(.shift) { result |= UInt32(shiftKey) }
        if modifiers.contains(.command) { result |= UInt32(cmdKey) }
        return result
    }

    // MARK: Display

    /// "⌃⌥C", with the key named by the current keyboard layout.
    var displayString: String { displayString(keyName: Self.currentLayoutKeyName) }

    func displayString(keyName: (UInt16) -> String?) -> String {
        modifierSymbols + (Self.specialKeyNames[keyCode] ?? keyName(keyCode)?.uppercased() ?? "Key \(keyCode)")
    }

    var modifierSymbols: String {
        (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "")
    }

    static let specialKeyNames: [UInt16: String] = [
        UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥", UInt16(kVK_Space): "Space", UInt16(kVK_Delete): "⌫",
        UInt16(kVK_Escape): "⎋", UInt16(kVK_ForwardDelete): "⌦", UInt16(kVK_ANSI_KeypadEnter): "⌤",
        UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→", UInt16(kVK_DownArrow): "↓", UInt16(kVK_UpArrow): "↑",
        UInt16(kVK_Home): "↖", UInt16(kVK_End): "↘", UInt16(kVK_PageUp): "⇞", UInt16(kVK_PageDown): "⇟",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4", UInt16(kVK_F5): "F5",
        UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8", UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10",
        UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12", UInt16(kVK_F13): "F13", UInt16(kVK_F14): "F14",
        UInt16(kVK_F15): "F15", UInt16(kVK_F16): "F16", UInt16(kVK_F17): "F17", UInt16(kVK_F18): "F18",
        UInt16(kVK_F19): "F19", UInt16(kVK_F20): "F20"
    ]

    /// The character a key produces in the current layout without modifiers (UCKeyTranslate), nil if it has none.
    static func currentLayoutKeyName(_ keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let name = String(utf16CodeUnits: characters, count: length)
        return name.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value != 0x7F } ? name : nil
    }

    // MARK: Menus

    /// For `NSMenuItem.keyEquivalent`. Empty when the key has no menu representation.
    var menuKeyEquivalent: String { menuKeyEquivalent(keyName: Self.currentLayoutKeyName) }

    func menuKeyEquivalent(keyName: (UInt16) -> String?) -> String {
        if let special = Self.menuSpecialKeys[keyCode] { return special }
        return keyName(keyCode)?.lowercased() ?? ""
    }

    /// Menus apply shift on their own when it is in the mask, so the mask keeps it.
    var menuModifierMask: NSEvent.ModifierFlags { modifiers }

    private static let menuSpecialKeys: [UInt16: String] = {
        func scalar(_ value: Int) -> String { String(UnicodeScalar(UInt32(value))!) }
        var table: [UInt16: String] = [
            UInt16(kVK_Return): "\r", UInt16(kVK_Tab): "\t", UInt16(kVK_Space): " ", UInt16(kVK_Delete): "\u{8}",
            UInt16(kVK_ForwardDelete): scalar(NSDeleteFunctionKey), UInt16(kVK_Escape): "\u{1B}",
            UInt16(kVK_LeftArrow): scalar(NSLeftArrowFunctionKey), UInt16(kVK_RightArrow): scalar(NSRightArrowFunctionKey),
            UInt16(kVK_UpArrow): scalar(NSUpArrowFunctionKey), UInt16(kVK_DownArrow): scalar(NSDownArrowFunctionKey),
            UInt16(kVK_Home): scalar(NSHomeFunctionKey), UInt16(kVK_End): scalar(NSEndFunctionKey),
            UInt16(kVK_PageUp): scalar(NSPageUpFunctionKey), UInt16(kVK_PageDown): scalar(NSPageDownFunctionKey)
        ]
        let function: [Int] = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                               kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (offset, code) in function.enumerated() { table[UInt16(code)] = scalar(NSF1FunctionKey + offset) }
        return table
    }()

    /// Shows this shortcut on a menu item (display only; the center fires the action).
    @MainActor func apply(to item: NSMenuItem) {
        item.keyEquivalent = menuKeyEquivalent
        item.keyEquivalentModifierMask = menuModifierMask
    }
}

// MARK: - Registrar

/// The part that talks to macOS, replaceable in tests.
@MainActor protocol HotKeyRegistrar: AnyObject {
    /// Called with the id of a registered hot key when it is pressed.
    var onPress: (@MainActor (UInt32) -> Void)? { get set }
    /// Returns `noErr` or the `OSStatus` macOS refused with.
    func register(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> OSStatus
    func unregister(id: UInt32)
}

/// Carbon `RegisterEventHotKey`: needs no Accessibility permission and no event tap.
/// The event handler is installed when the first hot key is registered, never before.
@MainActor final class CarbonHotKeyRegistrar: HotKeyRegistrar {
    var onPress: (@MainActor (UInt32) -> Void)?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?

    private static let signature: OSType = 0x4646_484B // 'FFHK'
    private nonisolated(unsafe) static weak var active: CarbonHotKeyRegistrar?

    func register(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> OSStatus {
        installHandlerIfNeeded()
        unregister(id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { refs[id] = ref }
        return status
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        Self.active = self
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            guard status == noErr, hotKey.signature == CarbonHotKeyRegistrar.signature else { return OSStatus(eventNotHandledErr) }
            let id = hotKey.id
            DispatchQueue.main.async { MainActor.assumeIsolated { CarbonHotKeyRegistrar.active?.onPress?(id) } }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}

// MARK: - Center

/// What happened when a shortcut was assigned.
enum ShortcutAssignment: Equatable, Sendable {
    case registered
    case cleared
    case invalid
    /// One of our own actions already uses it.
    case duplicate(of: String)
    /// macOS refused: another app (or the system) owns this combination.
    case ownedByAnotherApp
    case failed(OSStatus)

    var isSuccess: Bool { self == .registered || self == .cleared }

    /// Text for the inline note next to the recorder; nil on success.
    func message(nameOf name: (String) -> String = { $0 }) -> String? {
        switch self {
        case .registered, .cleared: nil
        case .invalid: "Use Control, Option or Command with a key."
        case .duplicate(let id): "Already used by \(name(id))."
        case .ownedByAnotherApp: "Another app or macOS already uses this shortcut."
        case .failed(let status): "macOS could not register this shortcut (error \(status))."
        }
    }
}

@MainActor final class GlobalShortcutCenter {
    static let shared = GlobalShortcutCenter()

    private struct Entry {
        var hotKeyID: UInt32
        var shortcut: KeyShortcut
        var handler: @MainActor () -> Void
    }

    private let registrar: HotKeyRegistrar
    private var entries: [String: Entry] = [:]
    private var nextHotKeyID: UInt32 = 1
    private(set) var isSuspended = false

    /// Creating the center registers nothing; the Carbon handler appears with the first `set`.
    init(registrar: HotKeyRegistrar = CarbonHotKeyRegistrar()) {
        self.registrar = registrar
        registrar.onPress = { [weak self] id in
            guard let self, !isSuspended, let entry = entries.values.first(where: { $0.hotKeyID == id }) else { return }
            entry.handler()
        }
    }

    func shortcut(for id: String) -> KeyShortcut? { entries[id]?.shortcut }

    /// Assigns (or replaces) the shortcut of an action. On failure the previous shortcut of that action stays.
    @discardableResult
    func set(_ shortcut: KeyShortcut, for id: String, handler: @escaping @MainActor () -> Void) -> ShortcutAssignment {
        guard shortcut.isValid else { return .invalid }
        if let other = entries.first(where: { $0.key != id && $0.value.shortcut == shortcut })?.key { return .duplicate(of: other) }
        let previous = entries[id]
        if isSuspended {
            entries[id] = Entry(hotKeyID: previous?.hotKeyID ?? allocateID(), shortcut: shortcut, handler: handler)
            return .registered
        }
        let hotKeyID = previous?.hotKeyID ?? allocateID()
        let status = registrar.register(keyCode: UInt32(shortcut.keyCode), modifiers: shortcut.carbonModifiers, id: hotKeyID)
        guard status == noErr else {
            if let previous { _ = registrar.register(keyCode: UInt32(previous.shortcut.keyCode), modifiers: previous.shortcut.carbonModifiers, id: previous.hotKeyID) }
            return status == OSStatus(eventHotKeyExistsErr) ? .ownedByAnotherApp : .failed(status)
        }
        entries[id] = Entry(hotKeyID: hotKeyID, shortcut: shortcut, handler: handler)
        return .registered
    }

    @discardableResult
    func set<Action: RawRepresentable>(_ shortcut: KeyShortcut, for action: Action, handler: @escaping @MainActor () -> Void) -> ShortcutAssignment where Action.RawValue == String {
        set(shortcut, for: action.rawValue, handler: handler)
    }

    func clear(_ id: String) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        registrar.unregister(id: entry.hotKeyID)
    }

    func clear<Action: RawRepresentable>(_ action: Action) where Action.RawValue == String { clear(action.rawValue) }

    /// Releases every hot key while a recorder is listening, so the pressed combination reaches it. Assignments are kept.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        for entry in entries.values { registrar.unregister(id: entry.hotKeyID) }
    }

    /// Registers the kept assignments again. Returns the actions macOS now refuses (another app took the key meanwhile).
    @discardableResult
    func resume() -> [String: ShortcutAssignment] {
        guard isSuspended else { return [:] }
        isSuspended = false
        var failures: [String: ShortcutAssignment] = [:]
        for (id, entry) in entries {
            let status = registrar.register(keyCode: UInt32(entry.shortcut.keyCode), modifiers: entry.shortcut.carbonModifiers, id: entry.hotKeyID)
            if status != noErr { failures[id] = status == OSStatus(eventHotKeyExistsErr) ? .ownedByAnotherApp : .failed(status) }
        }
        return failures
    }

    private func allocateID() -> UInt32 {
        defer { nextHotKeyID += 1 }
        return nextHotKeyID
    }
}

// MARK: - Recorder

/// A compact field like System Settings: click, press the combination, Escape cancels, Delete clears.
/// `onChange` applies the new shortcut (nil clears) and returns the outcome so a refusal shows inline.
struct ShortcutRecorder: View {
    var title: String
    var shortcut: KeyShortcut?
    var center: GlobalShortcutCenter = .shared
    /// Turns the id of the action that already uses a shortcut into the name to show.
    var nameOf: (String) -> String = { $0 }
    var onChange: (KeyShortcut?) -> ShortcutAssignment

    @State private var recorder = ShortcutRecordingSession()
    @State private var note: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 4) {
                Button { recorder.isRecording ? stop() : start() } label: {
                    Text(label)
                        .monospacedDigit()
                        .frame(minWidth: 110)
                        .foregroundStyle(shortcut == nil && !recorder.isRecording ? .secondary : .primary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("\(title) shortcut")
                .accessibilityValue(recorder.isRecording ? "Recording" : shortcut?.displayString ?? "None")
                .accessibilityHint(recorder.isRecording ? "Press the new shortcut. Escape cancels, Delete clears." : "Activate to record a new shortcut.")
                if shortcut != nil, !recorder.isRecording {
                    Button { _ = apply(nil) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear \(title) shortcut")
                }
            }
            if let note {
                Text(note).font(.caption).foregroundStyle(.red).accessibilityLabel("\(title) shortcut problem: \(note)")
            }
        }
        .onDisappear { stop() }
    }

    private var label: String {
        recorder.isRecording ? "Type Shortcut…" : (shortcut?.displayString ?? "Record Shortcut")
    }

    private func start() {
        note = nil
        center.suspend()
        recorder.start { event in handle(event) }
    }

    private func stop() {
        guard recorder.isRecording else { return }
        recorder.stop()
        center.resume()
    }

    /// True when the key was used by the recorder and must not reach the window.
    private func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(KeyShortcut.relevantModifiers)
        switch Int(event.keyCode) {
        case kVK_Escape where modifiers.isEmpty:
            stop()
        case kVK_Delete where modifiers.isEmpty, kVK_ForwardDelete where modifiers.isEmpty:
            stop()
            _ = apply(nil)
        default:
            guard let candidate = KeyShortcut(event: event) else { return true }
            guard candidate.isValid else { note = ShortcutAssignment.invalid.message(); return true }
            stop()
            _ = apply(candidate)
        }
        return true
    }

    private func apply(_ new: KeyShortcut?) -> ShortcutAssignment {
        let result = onChange(new)
        note = result.message(nameOf: nameOf)
        return result
    }
}

/// Owns the local key monitor; it only sees this app's events, and only while its own window is key.
@MainActor @Observable
final class ShortcutRecordingSession {
    private(set) var isRecording = false
    @ObservationIgnored private var monitor: Any?

    func start(_ handler: @escaping @MainActor (NSEvent) -> Bool) {
        stop()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard NSApp.keyWindow != nil else { return event }
            let consumed = MainActor.assumeIsolated { handler(event) }
            return consumed ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
    }
}
