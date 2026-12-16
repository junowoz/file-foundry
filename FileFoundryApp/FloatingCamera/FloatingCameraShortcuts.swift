import AppKit
import Carbon.HIToolbox
import Observation

/// What a global shortcut (or its menu item) does.
enum FloatingCameraShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case toggleCamera, toggleText, toggleRingLight, larger, smaller, mirror

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggleCamera: "Camera"
        case .toggleText: "Text"
        case .toggleRingLight: "Ring Light"
        case .larger: "Larger"
        case .smaller: "Smaller"
        case .mirror: "Mirror Image"
        }
    }

    /// Key codes, not characters: the bracket keys sit elsewhere on other keyboard layouts.
    var defaultShortcut: KeyShortcut {
        let code: Int
        switch self {
        case .toggleCamera: code = kVK_ANSI_C
        case .toggleText: code = kVK_ANSI_T
        case .toggleRingLight: code = kVK_ANSI_L
        case .larger: code = kVK_ANSI_RightBracket
        case .smaller: code = kVK_ANSI_LeftBracket
        case .mirror: code = kVK_ANSI_M
        }
        return KeyShortcut(keyCode: UInt16(code), modifiers: [.control, .option])
    }

    @MainActor
    func perform(controller: FloatingCameraController = .shared, ringLight: RingLightController = .shared) {
        switch self {
        case .toggleCamera: controller.toggle()
        case .toggleText: controller.settings.label.enabled.toggle()
        case .toggleRingLight: ringLight.toggle()
        case .larger: controller.stepLarger()
        case .smaller: controller.stepSmaller()
        case .mirror: controller.settings.mirrored.toggle()
        }
    }
}

/// Saves one shortcut per action. An action missing from the file has its default; one that was cleared stays cleared.
struct FloatingCameraShortcutStore {
    var defaults: UserDefaults = .standard
    static let key = "floatingCamera.shortcuts.v1"

    private struct Entry: Codable { var shortcut: KeyShortcut? }

    /// Decodes an entry or yields nil, so one damaged entry does not drop the others.
    private struct Lossy: Decodable {
        var entry: Entry?
        init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
    }

    func load() -> [FloatingCameraShortcutAction: KeyShortcut?] {
        var result: [FloatingCameraShortcutAction: KeyShortcut?] = [:]
        for action in FloatingCameraShortcutAction.allCases { result[action] = .some(action.defaultShortcut) }
        guard let data = defaults.data(forKey: Self.key),
              let stored = try? JSONDecoder().decode([String: Lossy].self, from: data) else { return result }
        for action in FloatingCameraShortcutAction.allCases {
            guard let entry = stored[action.rawValue]?.entry else { continue }
            if let shortcut = entry.shortcut {
                if shortcut.isValid { result[action] = .some(shortcut) }
            } else {
                result[action] = .some(nil)
            }
        }
        return result
    }

    func save(_ shortcuts: [FloatingCameraShortcutAction: KeyShortcut?]) {
        var stored: [String: Entry] = [:]
        for (action, shortcut) in shortcuts where shortcut != action.defaultShortcut { stored[action.rawValue] = Entry(shortcut: shortcut) }
        if stored.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

/// The six camera shortcuts: what they are, which are registered and why one was refused.
@MainActor @Observable
final class FloatingCameraShortcuts {
    static let shared = FloatingCameraShortcuts()

    private(set) var shortcuts: [FloatingCameraShortcutAction: KeyShortcut?]
    /// Why a saved shortcut is not active, for the Shortcuts tab. Never shown as an alert.
    private(set) var problems: [FloatingCameraShortcutAction: String] = [:]

    @ObservationIgnored private let store: FloatingCameraShortcutStore
    @ObservationIgnored private let center: GlobalShortcutCenter
    @ObservationIgnored private let perform: @MainActor (FloatingCameraShortcutAction) -> Void
    @ObservationIgnored private var registered = false

    init(store: FloatingCameraShortcutStore = FloatingCameraShortcutStore(), center: GlobalShortcutCenter = .shared,
         perform: @escaping @MainActor (FloatingCameraShortcutAction) -> Void = { $0.perform() }) {
        self.store = store
        self.center = center
        self.perform = perform
        shortcuts = store.load()
    }

    func shortcut(for action: FloatingCameraShortcutAction) -> KeyShortcut? { shortcuts[action] ?? nil }

    /// The shortcuts a menu shows.
    var assigned: [FloatingCameraShortcutAction: KeyShortcut] { shortcuts.compactMapValues { $0 } }

    var isDefault: Bool { FloatingCameraShortcutAction.allCases.allSatisfy { shortcut(for: $0) == $0.defaultShortcut } }

    /// Registers the saved shortcuts with macOS. Called once from the app delegate on a GUI launch, never from the command line or tests.
    func registerAll() {
        guard !registered else { return }
        registered = true
        for action in FloatingCameraShortcutAction.allCases { activate(action) }
    }

    /// Assigns a shortcut (nil clears it). A refusal leaves the old shortcut in place and is returned for the recorder to show.
    func assign(_ shortcut: KeyShortcut?, to action: FloatingCameraShortcutAction) -> ShortcutAssignment {
        problems[action] = nil
        guard let shortcut else {
            center.clear(action)
            shortcuts[action] = .some(nil)
            store.save(shortcuts)
            return .cleared
        }
        let result = center.set(shortcut, for: action) { [perform] in perform(action) }
        if result.isSuccess {
            shortcuts[action] = .some(shortcut)
            store.save(shortcuts)
        }
        return result
    }

    func restoreDefaults() {
        for action in FloatingCameraShortcutAction.allCases { center.clear(action) }
        shortcuts = FloatingCameraShortcutAction.allCases.reduce(into: [:]) { $0[$1] = .some($1.defaultShortcut) }
        problems = [:]
        store.save(shortcuts)
        for action in FloatingCameraShortcutAction.allCases { activate(action) }
    }

    private func activate(_ action: FloatingCameraShortcutAction) {
        guard let shortcut = shortcut(for: action) else { return }
        let result = center.set(shortcut, for: action) { [perform] in perform(action) }
        problems[action] = result.message { id in FloatingCameraShortcutAction(rawValue: id)?.title ?? id }
    }
}
