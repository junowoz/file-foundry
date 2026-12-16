import AppKit

/// Everything the menu shows, so the menu can be built and tested without the camera.
struct FloatingCameraMenuState: Equatable {
    var state: FloatingCameraState
    var shape: FloatingCameraShape
    var height: CGFloat
    var cameraID: String?
    var devices: [FloatingCameraDeviceInfo]
    var mirrored: Bool
    var centerStageSupported: Bool
    var centerStageEnabled: Bool
    var aspect: FloatingCameraAspect = .square
    var corner: FloatingCameraCornerPreset?
    var textOn = false
    var ringLightOn = false
    /// Shown next to the items they trigger; an action without one shows nothing.
    var shortcuts: [FloatingCameraShortcutAction: KeyShortcut] = [:]

    var isOn: Bool { state == .on || state == .starting }
}

enum FloatingCameraMenuAction {
    case run(FloatingCameraShortcutAction)
    case openCameraSettings, centerStage, videoEffects, openApp, quit
    case shape(FloatingCameraShape)
    case aspect(FloatingCameraAspect)
    case size(FloatingCameraSize)
    case corner(FloatingCameraCornerPreset)
    case camera(String?)
}

enum FloatingCameraMenu {
    /// Fills `menu` from `state`. The one builder behind both the menu bar item and the bubble's right-click menu.
    @MainActor
    static func populate(_ menu: NSMenu, state: FloatingCameraMenuState, target: AnyObject?, action: Selector?) {
        menu.removeAllItems()
        menu.autoenablesItems = false

        func add(_ title: String, _ item: FloatingCameraMenuAction, checked: Bool = false, enabled: Bool = true, to menu: NSMenu = menu) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = target
            entry.representedObject = item
            entry.state = checked ? .on : .off
            entry.isEnabled = enabled
            if case .run(let shortcutAction) = item { state.shortcuts[shortcutAction]?.apply(to: entry) }
            menu.addItem(entry)
        }
        func submenu(_ title: String, _ fill: (NSMenu) -> Void) {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let child = NSMenu(title: title)
            child.autoenablesItems = false
            fill(child)
            parent.submenu = child
            menu.addItem(parent)
        }

        if state.state == .permissionDenied { add("Open Camera Settings", .openCameraSettings) }
        add(state.isOn ? "Hide Camera" : "Show Camera", .run(.toggleCamera))
        add("Text", .run(.toggleText), checked: state.textOn)
        add("Ring Light", .run(.toggleRingLight), checked: state.ringLightOn)
        menu.addItem(.separator())
        submenu("Shape") { sub in
            for shape in FloatingCameraShape.allCases { add(shape.title, .shape(shape), checked: shape == state.shape, to: sub) }
            sub.addItem(.separator())
            for aspect in FloatingCameraAspect.allCases {
                add(aspect.title, .aspect(aspect), checked: state.shape.allowsAspect && aspect == state.aspect, enabled: state.shape.allowsAspect, to: sub)
            }
        }
        submenu("Size") { sub in
            let current = FloatingCameraSize.matching(height: state.height)
            for size in FloatingCameraSize.allCases { add(size.title, .size(size), checked: size == current, to: sub) }
            sub.addItem(.separator())
            add("Larger", .run(.larger), to: sub)
            add("Smaller", .run(.smaller), to: sub)
        }
        submenu("Position") { sub in
            for corner in FloatingCameraCornerPreset.allCases { add(corner.title, .corner(corner), checked: corner == state.corner, to: sub) }
        }
        submenu("Camera") { sub in
            add("Automatic", .camera(nil), checked: state.cameraID == nil, to: sub)
            if !state.devices.isEmpty { sub.addItem(.separator()) }
            for device in state.devices { add(device.name, .camera(device.id), checked: device.id == state.cameraID, to: sub) }
        }
        add("Mirror Image", .run(.mirror), checked: state.mirrored)
        if state.centerStageSupported { add("Center Stage", .centerStage, checked: state.centerStageEnabled) }
        add("Video Effects\u{2026}", .videoEffects, enabled: state.isOn)
        menu.addItem(.separator())
        add("Open File Foundry", .openApp)
        add("Quit File Foundry", .quit)
    }
}

/// Target and delegate for the menu: rebuilds it just before it opens and forwards clicks to the controller.
///
/// The shortcuts are also global hot keys, so they are released while a menu is open: the menu item's own key
/// equivalent then handles the press, and an action never runs twice.
@MainActor
final class FloatingCameraMenuController: NSObject, NSMenuDelegate {
    static let shared = FloatingCameraMenuController()
    let menu = NSMenu(title: "Floating Camera")
    private var suspendedHotKeys = false

    override private init() {
        super.init()
        menu.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        var state = FloatingCameraController.shared.menuState
        state.ringLightOn = RingLightController.shared.isOn
        state.shortcuts = FloatingCameraShortcuts.shared.assigned
        FloatingCameraMenu.populate(menu, state: state, target: self, action: #selector(menuItemChosen(_:)))
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard !GlobalShortcutCenter.shared.isSuspended else { return }
        GlobalShortcutCenter.shared.suspend()
        suspendedHotKeys = true
    }

    func menuDidClose(_ menu: NSMenu) {
        guard suspendedHotKeys else { return }
        suspendedHotKeys = false
        GlobalShortcutCenter.shared.resume()
    }

    @objc private func menuItemChosen(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? FloatingCameraMenuAction else { return }
        let controller = FloatingCameraController.shared
        switch action {
        case .run(let shortcutAction): shortcutAction.perform()
        case .openCameraSettings: controller.openCameraSettings()
        case .centerStage: controller.setCenterStage(!controller.centerStageEnabled)
        case .videoEffects: controller.showVideoEffects()
        case .shape(let shape): controller.setShape(shape)
        case .aspect(let aspect): controller.setAspect(aspect)
        case .size(let size): controller.setSize(size)
        case .corner(let corner): controller.setCorner(corner)
        case .camera(let id): controller.setCamera(id)
        case .openApp: MainWindow.open()
        case .quit: NSApp.terminate(nil)
        }
    }
}

/// The menu bar item. Follows the "Show in menu bar" setting and fills in while the camera is on.
@MainActor
final class FloatingCameraStatusItem {
    private let item: NSStatusItem
    private unowned let controller: FloatingCameraController

    init(controller: FloatingCameraController) {
        self.controller = controller
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.menu = FloatingCameraMenuController.shared.menu
        item.button?.toolTip = "Floating Camera"
        item.button?.setAccessibilityLabel("Floating Camera")
    }

    deinit { MainActor.assumeIsolated { NSStatusBar.system.removeStatusItem(item) } }

    func update() {
        item.isVisible = controller.settings.showInMenuBar || controller.menuBarItemRequired
        item.button?.image = Self.icon(filled: controller.isOn)
    }

    /// "web.camera" needs macOS 13; "video" is the fallback.
    static func icon(filled: Bool) -> NSImage? {
        for name in filled ? ["web.camera.fill", "video.fill"] : ["web.camera", "video"] {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: "Floating Camera") {
                image.isTemplate = true
                return image
            }
        }
        return nil
    }
}
